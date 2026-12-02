import AppKit
import ImageIO

/// All rail shapes are drawn outward-to-inward. Only the paint is mirrored.
@MainActor
enum EdgeTabMaterials {
    static let canvasBase = color(0xEFECE4)
    private static let ink = color(0x2B251F)
    private static let ivory = color(0xFBF4E6)
    private static let brass = color(0xC29958)
    private static let printPaper = color(0xF7EBD4)
    private static let printInk = color(0x191713)
    private static let lightInk = color(0xFFF9ED)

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
        mutating func nextPaperEdge() -> CGFloat {
            state = (1664525 &* state &+ 1013904223) & 0xFFFFFFFF
            return CGFloat(state) / 4294967296
        }
    }

    static func rail(_ context: CGContext, in bounds: CGRect, side: EdgeTabSide, seed: Seed, style: EdgeEarStyle,
                     accent: NSColor, hover: CGFloat, highlighted: Bool,
                     dropTint: NSColor? = nil) -> (captionCenter: CGPoint, textColor: NSColor) {
        let compact = bounds.width <= 14
        let body = railBody(in: bounds, hover: hover)
        let outline = railShape(in: body, style: style, seed: seed)
        let tone = base(for: style, accent: accent, highlighted: highlighted, legacyPalette: true)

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
        railBorder(context, outline: outline, body: body, foreground: foreground, aiOutline: false, dropTint: dropTint)
        context.restoreGState()

        // The pointed ribbon leaves less room around its dip. Keep the title out of it.
        let shift: CGFloat = style == .ribbonBookmark ? (compact ? 1.0 : 2.5) : 0
        let captionX = body.midX - shift
        let x = side == .left ? bounds.minX + captionX : bounds.maxX - captionX
        let y = bounds.midY - (style == .jadePlaque && !compact ? 3 : 0)
        return (CGPoint(x: x, y: y), foreground)
    }

    static func containsRailPoint(_ point: CGPoint, in bounds: CGRect, side: EdgeTabSide,
                                  seed: Seed, style: EdgeEarStyle, hover: CGFloat) -> Bool {
        guard bounds.contains(point) else { return false }
        let x = side == .left ? point.x - bounds.minX : bounds.maxX - point.x
        let body = railBody(in: bounds, hover: hover)
        return railShape(in: body, style: style, seed: seed).contains(CGPoint(x: x, y: point.y - bounds.minY))
    }

    private static func railBody(in bounds: CGRect, hover: CGFloat) -> CGRect {
        let travel: CGFloat = bounds.width <= 14 ? 4 : 5
        return CGRect(x: 0, y: 0.5, width: bounds.width - travel * (1 - hover), height: max(0, bounds.height - 1))
    }

    static func presentationOutline(in bounds: CGRect, side: EdgeTabSide, seed: Seed, style: EdgeEarStyle,
                                    vertical: Bool) -> CGPath {
        var transform = faceTransform(in: bounds, side: side)
        let path = presentationShape(in: CGRect(origin: .zero, size: bounds.size), style: style, seed: seed, vertical: vertical)
        return path.copy(using: &transform) ?? CGMutablePath()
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

    struct Face {
        let accent: NSColor
        let seed: Seed
        let style: EdgeEarStyle
        let highlighted: Bool
        let motion: CGFloat
        let breath: CGFloat
        let dark: Bool
        let aiOutline: Bool
        let dropTint: NSColor?
    }

    static func drawFace(_ context: CGContext, in bounds: CGRect, side: EdgeTabSide, face: Face,
                         vertical: Bool = false, minimumFaceWidth: CGFloat = 0, bindingMarkInset: CGFloat? = nil,
                         printClearance: CGFloat = 0) -> NSColor {
        let body = CGRect(origin: .zero, size: bounds.size)
        let outline = presentationShape(in: body, style: face.style, seed: face.seed, vertical: vertical)
        // CSS positions the face at its left edge; compact horizontal padding can exceed the visible paper.
        let paintWidth = max(body.width, minimumFaceWidth)
        let paintRect = CGRect(x: side == .right ? body.width - paintWidth : 0, y: 0,
                               width: paintWidth, height: body.height)
        let tone = base(for: face.style, accent: face.accent, highlighted: face.highlighted)
        let foreground: NSColor
        if face.style == .jadePlaque {
            foreground = face.dark ? lightInk : printInk
        } else {
            foreground = textColor(over: tone, dark: printInk, light: lightInk)
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(faceTransform(in: bounds, side: side))
        context.addPath(outline)
        context.clip()

        switch face.style {
        case .tornPaper, .ribbonBookmark, .watercolorXuan:
            paintPaper(context, in: paintRect, outline: outline, tone: tone, face: face, vertical: vertical)
            if face.style == .tornPaper {
                vermilionRules(context, in: body, vertical: vertical, bindingMarkInset: bindingMarkInset)
                if let hillsPlate {
                    printImpression(context, plate: hillsPlate, in: body, face: face, vertical: vertical,
                                    clearance: printClearance, bindingMarkInset: bindingMarkInset)
                }
            } else if face.style == .watercolorXuan {
                if let bambooStonePlate {
                    printImpression(context, plate: bambooStonePlate, in: body, face: face, vertical: vertical,
                                    clearance: printClearance, bindingMarkInset: bindingMarkInset)
                } else {
                    bambooSprig(context, in: body, tint: face.accent, vertical: vertical)
                }
            }
        case .jadePlaque:
            let ground = face.dark ? jadeGround(face.accent, dark: true) : tone
            context.setFillColor(ground.withAlphaComponent(face.dark ? 0.93 : 0.91).cgColor)
            context.fill(paintRect)
            gradient(context, in: paintRect, colors: [
                lightInk.withAlphaComponent(face.dark ? 0.015 : 0.035),
                lightInk.withAlphaComponent(face.dark ? 0.085 : 0.23),
            ])
            jadeVein(context, in: body, seed: face.seed, dark: face.dark, vertical: vertical)
            stroke(context, path: outline, color: lightInk.withAlphaComponent(face.dark ? 0.34 : 0.62), width: 1.5)
            context.setFillColor(printInk.withAlphaComponent(face.dark ? 0.18 : 0.1).cgColor)
            context.fill(CGRect(x: body.minX, y: body.minY, width: body.width, height: 0.75))
        }
        let sheen = face.breath > 0 ? face.breath : (face.style == .jadePlaque ? 0.34 : 0)
        if sheen > 0 {
            let top = CGRect(x: paintRect.minX, y: paintRect.maxY - paintRect.height * 0.48,
                             width: paintRect.width, height: paintRect.height * 0.48)
            context.saveGState()
            context.clip(to: top)
            gradient(context, in: top, colors: [NSColor.white.withAlphaComponent(0), lightInk.withAlphaComponent(sheen * (face.dark && face.style == .jadePlaque ? 0.19 : 0.36))])
            context.restoreGState()
        }
        if face.style == .jadePlaque {
            jadeCord(context, in: body, vertical: vertical, dark: face.dark)
        }
        railBorder(context, outline: outline, body: body, foreground: foreground,
                   aiOutline: face.aiOutline, dropTint: face.dropTint)
        return foreground
    }

    private static func faceTransform(in bounds: CGRect, side: EdgeTabSide) -> CGAffineTransform {
        CGAffineTransform(translationX: side == .left ? bounds.minX : bounds.maxX, y: bounds.minY)
            .scaledBy(x: side == .left ? 1 : -1, y: 1)
    }

    // The local positive x axis always points from the binding to the free cut.
    private static func paintPaper(_ context: CGContext, in rect: CGRect, outline: CGPath,
                                   tone: NSColor, face: Face, vertical: Bool) {
        switch face.style {
        case .tornPaper:
            gradient(context, in: rect, colors: [mixed(tone, printPaper, 0.30), tone, mixed(tone, face.accent, 0.23)],
                     horizontal: true, locations: [0, 0.38, 1])
        case .ribbonBookmark:
            gradient(context, in: rect, colors: [mixed(tone, printInk, 0.13), tone, mixed(tone, printPaper, 0.045)],
                     horizontal: true, locations: [0, 0.27, 1])
            bookmarkStripes(context, in: rect, vertical: vertical)
        case .watercolorXuan:
            gradient(context, in: rect, colors: [color(0xEDE0C7), color(0xFBF2DF), printPaper],
                     horizontal: true, locations: [0, 0.3, 1])
            let depth = min(rect.width * 0.64, vertical ? 29 : 70)
            let bloom = CGRect(x: rect.maxX - depth * 0.82, y: rect.maxY - rect.height * 0.75,
                               width: depth, height: rect.height * 1.05)
            watercolorBloom(context, in: bloom, tint: face.accent, seed: face.seed, strength: 0.9)
            let foot = CGRect(x: rect.minX - depth * 0.23, y: rect.minY - rect.height * 0.24,
                              width: depth * 0.85, height: rect.height * 0.76)
            watercolorBloom(context, in: foot, tint: face.accent, seed: face.seed, strength: 0.43)
            let laidLines = CGMutablePath()
            for y in stride(from: rect.minY + 1.25, to: rect.maxY, by: 3.6) {
                laidLines.move(to: CGPoint(x: rect.minX, y: y))
                laidLines.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            stroke(context, path: laidLines, color: color(0x9B8764).withAlphaComponent(0.14), width: 0.42)
        case .jadePlaque:
            return
        }

        context.setFillColor(face.accent.withAlphaComponent(0.87).cgColor)
        context.fill(CGRect(x: 0, y: rect.minY, width: face.style == .watercolorXuan ? 2 : 1.5, height: rect.height))
        if let paperGrain {
            context.saveGState()
            context.setAlpha(face.style == .watercolorXuan ? 0.26 : 0.23)
            context.setBlendMode(.multiply)
            context.draw(paperGrain, in: CGRect(x: rect.minX, y: rect.minY, width: 140, height: 140), byTiling: true)
            context.restoreGState()
        }

        if face.style == .tornPaper {
            if face.motion > 0 { paperCurl(context, in: rect, amount: face.motion) }
            // The outermost paper fibers remain uninked along the deckle.
            context.saveGState()
            context.clip(to: CGRect(x: rect.maxX - 4, y: rect.minY, width: 4, height: rect.height))
            stroke(context, path: outline, color: lightInk.withAlphaComponent(0.58 + face.motion * 0.29), width: 1.65)
            context.restoreGState()
        } else if face.style == .ribbonBookmark && !vertical {
            bookFold(context, in: rect)
        }
    }

    // Ruled borders on coloured title slips leave the torn end and the printed count open.
    private static func vermilionRules(_ context: CGContext, in rect: CGRect, vertical: Bool, bindingMarkInset: CGFloat?) {
        let reveal = vertical ? 1 : min(1, max(0, (rect.width - 28) / 36))
        guard reveal > 0 else { return }
        let cinnabar = color(0x934332)
        context.saveGState()
        defer { context.restoreGState() }
        if let inset = bindingMarkInset {
            context.addRect(rect)
            context.addEllipse(in: CGRect(x: rect.minX + inset - 4.25, y: rect.maxY - inset - 4.25,
                                          width: 8.5, height: 8.5))
            context.clip(using: .evenOdd)
        }
        for (inset, weight) in [(CGFloat(2.2), CGFloat(0.75)), (CGFloat(4.1), CGFloat(0.42))] {
            let rule = CGMutablePath()
            if vertical {
                let end = min(rect.maxY - 6, rect.minY + 27 + inset)
                rule.move(to: CGPoint(x: rect.minX + inset, y: end))
                rule.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY - inset))
                rule.addLine(to: CGPoint(x: rect.maxX - 2.5 - inset, y: rect.maxY - inset))
                rule.addLine(to: CGPoint(x: rect.maxX - 2.5 - inset, y: end))
            } else {
                let end = rect.maxX - 4.5 - inset
                rule.move(to: CGPoint(x: end, y: rect.minY + inset))
                rule.addLine(to: CGPoint(x: rect.minX + inset, y: rect.minY + inset))
                rule.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY - inset))
                rule.addLine(to: CGPoint(x: end, y: rect.maxY - inset))
            }
            stroke(context, path: rule, color: cinnabar.withAlphaComponent(0.56 * reveal), width: weight)
        }
    }

    // A small bamboo print sits in the fore-edge corner of the writing paper. The narrow
    // spine takes the sprig down its edge, outside the upright title and progress figures.
    private static func bambooSprig(_ context: CGContext, in rect: CGRect, tint: NSColor, vertical: Bool) {
        let reveal = vertical ? 1 : min(1, max(0, (rect.width - 36) / 36))
        guard reveal > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.maxX - 0.8, y: rect.maxY - 0.8)
        if vertical {
            context.concatenate(CGAffineTransform(a: 0, b: -0.86, c: -0.47, d: 0, tx: 0, ty: 0))
        } else {
            let widthScale = min(1, max(0.65, rect.width / 166))
            let margin = max(1, rect.height / 2 - 9.25)
            context.scaleBy(x: -widthScale, y: -min(0.78, margin / 16))
        }
        let pigment = mixed(color(0x384838), tint, 0.32)
        let stalk = CGMutablePath()
        stalk.move(to: CGPoint(x: 0, y: 16))
        stalk.addQuadCurve(to: CGPoint(x: 24, y: 1), control: CGPoint(x: 9, y: 7))
        stalk.move(to: CGPoint(x: 8.5, y: 9.3))
        stalk.addQuadCurve(to: CGPoint(x: 16, y: 11), control: CGPoint(x: 12, y: 8.8))
        stroke(context, path: stalk, color: pigment.withAlphaComponent(0.54 * reveal), width: 0.70)

        func leaf(from start: CGPoint, to tip: CGPoint, width: CGFloat) {
            let dx = tip.x - start.x, dy = tip.y - start.y
            let length = hypot(dx, dy)
            let nx = -dy / length * width, ny = dx / length * width
            let leaf = CGMutablePath()
            leaf.move(to: start)
            leaf.addQuadCurve(to: tip, control: CGPoint(x: start.x + 0.44 * dx + nx, y: start.y + 0.44 * dy + ny))
            leaf.addQuadCurve(to: start, control: CGPoint(x: start.x + 0.68 * dx - nx * 0.65,
                                                         y: start.y + 0.68 * dy - ny * 0.65))
            context.addPath(leaf)
            context.fillPath()
        }
        context.setFillColor(pigment.withAlphaComponent(0.52 * reveal).cgColor)
        leaf(from: CGPoint(x: 6, y: 11), to: CGPoint(x: 5.1, y: 2.4), width: 1.9)
        leaf(from: CGPoint(x: 8.8, y: 9), to: CGPoint(x: 11.8, y: 1.1), width: 1.8)
        leaf(from: CGPoint(x: 13.3, y: 10), to: CGPoint(x: 19.5, y: 16), width: 1.8)
        context.setFillColor(pigment.withAlphaComponent(0.37 * reveal).cgColor)
        leaf(from: CGPoint(x: 15.2, y: 10.6), to: CGPoint(x: 25.2, y: 11.2), width: 1.55)
        leaf(from: CGPoint(x: 17, y: 4.4), to: CGPoint(x: 26.2, y: 4), width: 1.45)
    }

    private static func printImpression(_ context: CGContext, plate: CGImage, in body: CGRect, face: Face,
                                        vertical: Bool, clearance: CGFloat, bindingMarkInset: CGFloat?) {
        guard clearance > 0 else { return }
        let hills = face.style == .tornPaper
        let aspect = CGFloat(plate.width) / CGFloat(plate.height)
        let width: CGFloat
        let y: CGFloat
        if vertical {
            let headInset: CGFloat = hills ? 4.7 : 1.5
            width = min(body.width - 1, max(0, clearance - headInset) * aspect)
            y = body.maxY - headInset - width / aspect
        } else {
            let inset: CGFloat = hills ? 5.4 : 2.0
            // A long title can use the entire middle line. Its margin still takes a small impression.
            let margin = max(0, body.height / 2 - 9.5 - inset)
            width = min(hills ? 71 : 51, max(margin * aspect, clearance), body.width - 7,
                        (body.height - 2 * inset) * aspect)
            y = hills ? body.minY + inset : body.maxY - inset - width / aspect
        }
        guard width > 7 else { return }
        let unfolded = vertical ? 1 : min(1, max(0, (body.width - 44) / 24))
        let reveal = min(1, (width - 7) / 9) * unfolded
        guard reveal > 0 else { return }
        let overhang: CGFloat = vertical ? 0 : 1.25
        let frame = CGRect(x: body.maxX + overhang - width, y: y, width: width, height: width / aspect)
        context.saveGState()
        defer { context.restoreGState() }
        if let inset = bindingMarkInset {
            context.addRect(body)
            context.addEllipse(in: CGRect(x: body.minX + inset - 4.25, y: body.maxY - inset - 4.25,
                                          width: 8.5, height: 8.5))
            context.clip(using: .evenOdd)
        }
        if hills {
            // The cropped peak bleeds into the cut end. The far hillside tapers into unprinted stock.
            context.translateBy(x: frame.minX + frame.maxX, y: 0)
            context.scaleBy(x: -1, y: 1)
            context.saveGState()
            let reserve = frame.offsetBy(dx: 0.55, dy: 0.52)
            context.clip(to: reserve, mask: plate)
            context.setFillColor(lightInk.withAlphaComponent(0.50 * reveal).cgColor)
            context.fill(reserve)
            context.restoreGState()
        }
        let pigment = hills ? mixed(face.accent, printInk, 0.54) : mixed(face.accent, color(0x273D33), 0.60)
        context.clip(to: frame, mask: plate)
        context.setFillColor(pigment.withAlphaComponent((hills ? 0.72 : 0.81) * reveal).cgColor)
        context.fill(frame)
    }

    private static let paperGrain = imageResource("EdgeTabPaperGrain")
    private static let hillsPlate = imageResource("EdgeTabHills")
    private static let bambooStonePlate = imageResource("EdgeTabBambooStone")

    private static func imageResource(_ name: String) -> CGImage? {
        let asset: URL?
        if let bundled = Bundle.main.url(forResource: name, withExtension: "png") {
            asset = bundled
        } else if Bundle.main.bundleURL.pathExtension == "app" {
            asset = nil
        } else {
            #if SWIFT_PACKAGE
            asset = Bundle.module.url(forResource: name, withExtension: "png")
            #else
            // Standalone swiftc render fixtures compile the source without a SwiftPM bundle.
            asset = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Resources/\(name).png")
            #endif
        }
        guard let asset, let source = CGImageSourceCreateWithURL(asset as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func bookmarkStripes(_ context: CGContext, in rect: CGRect, vertical: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        if vertical {
            context.translateBy(x: rect.width, y: 0)
            context.rotate(by: .pi / 2)
        }
        let length = vertical ? rect.height : rect.width
        let width = vertical ? rect.width : rect.height
        // Compact horizontal paint may extend to 50 pt beyond its clipped paper; keep that state in plain stitches.
        let plainLength: CGFloat = vertical ? 44 : 50
        let motifOpacity = min(1, max(0, (length - plainLength) / 17))
        let motifEnd = length - 9
        let motifStart = motifEnd - 36
        let thread = mixed(brass, ivory, 0.53)
        let selvage = CGMutablePath()
        let replaced = CGMutablePath()
        for (index, y) in [CGFloat(2.25), width - 4.25].enumerated() {
            let brocadeEdge = index == (vertical ? 1 : 0) && motifOpacity > 0
            context.setFillColor(thread.withAlphaComponent(0.52).cgColor)
            let seam = CGRect(x: 0, y: y + 0.75, width: length, height: 0.6)
            if brocadeEdge {
                context.fill(CGRect(x: 0, y: seam.minY, width: motifStart, height: seam.height))
                context.fill(CGRect(x: motifEnd, y: seam.minY, width: length - motifEnd, height: seam.height))
                context.setFillColor(thread.withAlphaComponent(0.52 * (1 - motifOpacity)).cgColor)
                context.fill(CGRect(x: motifStart, y: seam.minY, width: motifEnd - motifStart, height: seam.height))
            } else {
                context.fill(seam)
            }
            for x in stride(from: CGFloat.zero, through: length, by: 2.25) {
                let stitches = brocadeEdge && (motifStart - 1..<motifEnd).contains(x) ? replaced : selvage
                stitches.move(to: CGPoint(x: x, y: y))
                stitches.addLine(to: CGPoint(x: x + 1, y: y + 1.9))
            }
        }
        stroke(context, path: selvage, color: lightInk.withAlphaComponent(0.26), width: 0.55)
        guard motifOpacity > 0 else { return }
        stroke(context, path: replaced, color: lightInk.withAlphaComponent(0.26 * (1 - motifOpacity)), width: 0.55)
        // Two mirrored key frets frame one open lozenge woven into the selvage.
        // Compress only the cross-grain on a spine, keeping its title column clear.
        let baseline: CGFloat = vertical ? width - 0.98 : 1.48
        let crossScale: CGFloat = vertical ? -0.56 : 1
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: motifStart + x, y: baseline + crossScale * y)
        }
        let fret = CGMutablePath()
        for mirrored in [false, true] {
            func end(_ x: CGFloat, _ y: CGFloat) -> CGPoint { point(mirrored ? 36 - x : x, y) }
            fret.move(to: end(0.5, 0.85))
            fret.addLine(to: end(8.3, 0.85))
            fret.addLine(to: end(8.3, 4.35))
            fret.addLine(to: end(2.2, 4.35))
            fret.addLine(to: end(2.2, 2.45))
            fret.addLine(to: end(5.4, 2.45))
        }
        context.setLineJoin(.miter)
        stroke(context, path: fret, color: thread.withAlphaComponent(0.71 * motifOpacity), width: 0.72)
        let flower = CGMutablePath()
        func lozenge(centerX: CGFloat, halfWidth: CGFloat, halfHeight: CGFloat) {
            flower.move(to: point(centerX - halfWidth, 2.65))
            flower.addLine(to: point(centerX, 2.65 + halfHeight))
            flower.addLine(to: point(centerX + halfWidth, 2.65))
            flower.addLine(to: point(centerX, 2.65 - halfHeight))
            flower.closeSubpath()
        }
        lozenge(centerX: 18, halfWidth: 5.4, halfHeight: 2.65)
        lozenge(centerX: 18, halfWidth: 2, halfHeight: 1.05)
        lozenge(centerX: 10.95, halfWidth: 1.6, halfHeight: 1.25)
        lozenge(centerX: 25.05, halfWidth: 1.6, halfHeight: 1.25)
        context.addPath(flower)
        context.setFillColor(thread.withAlphaComponent(0.87 * motifOpacity).cgColor)
        context.fillPath(using: .evenOdd)
        let warp = CGMutablePath()
        warp.move(to: point(13.65, 2.8))
        warp.addLine(to: point(17.8, 4.88))
        warp.move(to: point(18.8, 0.78))
        warp.addLine(to: point(22.1, 2.45))
        stroke(context, path: warp, color: ivory.withAlphaComponent(0.67 * motifOpacity), width: 0.45)
    }

    private static func jadeCord(_ context: CGContext, in rect: CGRect, vertical: Bool, dark: Bool) {
        // Place the bore beside the title column so even the short, rotated launcher stays clear.
        let detail = vertical ? min(1, max(0, (rect.height - 44) / 22)) : min(1, max(0, (rect.width - 18) / 22))
        let hole = CGPoint(x: rect.maxX - (vertical ? 6.6 : 5.8 + 4.0 * detail),
                           y: rect.maxY - (vertical ? 10 : 7.9))
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: hole.x, y: hole.y)
        let bore = CGRect(x: -1.5, y: -1.5, width: 3.0, height: 3.0)
        context.setFillColor((dark ? lightInk : printInk).withAlphaComponent(dark ? 0.35 : 0.46).cgColor)
        context.fillEllipse(in: bore.offsetBy(dx: 0, dy: -0.55))
        context.setFillColor(mixed(printInk, color(0x456157), 0.38).withAlphaComponent(0.88).cgColor)
        context.fillEllipse(in: bore)
        context.rotate(by: vertical ? .pi / 2.2 : .pi / 5.5)
        context.scaleBy(x: 0.46 + 0.54 * detail, y: 0.44 + 0.56 * detail)
        let loop = CGMutablePath()
        loop.move(to: CGPoint(x: -0.45, y: -0.35))
        loop.addCurve(to: CGPoint(x: 4.7, y: 1.05), control1: CGPoint(x: 1.0, y: 2.25),
                      control2: CGPoint(x: 4.4, y: 2.9))
        loop.addCurve(to: CGPoint(x: 1.4, y: -0.05), control1: CGPoint(x: 4.95, y: -0.3),
                      control2: CGPoint(x: 2.45, y: -1.1))
        // One free end emerges from the turn; the other remains threaded through the bore.
        loop.addQuadCurve(to: CGPoint(x: 1.7 + 2.85 * detail, y: -0.5 - 1.6 * detail),
                          control: CGPoint(x: 1.55, y: -0.5 - 1.95 * detail))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let silk = dark ? mixed(brass, ivory, 0.48) : color(0x455F57)
        stroke(context, path: loop, color: silk.withAlphaComponent(0.93), width: 1.08)
    }

    private static func paperCurl(_ context: CGContext, in rect: CGRect, amount: CGFloat) {
        let band = CGRect(x: rect.maxX - 16, y: rect.minY, width: 16, height: rect.height)
        let curl = CGMutablePath()
        curl.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        curl.addQuadCurve(to: CGPoint(x: band.minX, y: rect.midY),
                          control: CGPoint(x: band.minX, y: rect.minY + rect.height * 0.12))
        curl.addLine(to: CGPoint(x: band.minX, y: rect.maxY))
        curl.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        curl.closeSubpath()
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(curl)
        context.clip()
        gradient(context, in: band, colors: [printInk.withAlphaComponent(0),
                                              printInk.withAlphaComponent(0.20 * amount),
                                              printInk.withAlphaComponent(0.025 * amount),
                                              lightInk.withAlphaComponent(0.46 * amount)],
                 horizontal: true, locations: [0, 0.12, 0.42, 1])
    }

    // Each wet imprint deposits a little more pigment at its rim as the water dries.
    private static func watercolorBloom(_ context: CGContext, in rect: CGRect, tint: NSColor,
                                        seed: Seed, strength: CGFloat) {
        let stops: [CGFloat] = [0.64, 0.37, 0.16, 0.21, 0]
        guard let pigment = makeGradient(stops.map { tint.withAlphaComponent($0 * strength) },
                                         locations: [0, 0.54, 0.79, 0.87, 1]) else { return }
        var random = seed
        for _ in 0..<4 {
            let x = rect.midX + (random.next() - 0.5) * rect.width * 0.42
            let y = rect.midY + (random.next() - 0.5) * rect.height * 0.45
            let rx = rect.width * (0.32 + random.next() * 0.23)
            let ry = rect.height * (0.34 + random.next() * 0.19)
            context.saveGState()
            context.translateBy(x: x, y: y)
            context.scaleBy(x: rx, y: ry)
            context.drawRadialGradient(pigment, startCenter: .zero, startRadius: 0,
                                       endCenter: .zero, endRadius: 1, options: [])
            context.restoreGState()
        }
    }

    private static func jadeVein(_ context: CGContext, in rect: CGRect, seed: Seed, dark: Bool, vertical: Bool) {
        let room = vertical ? rect.height - 49 : rect.width - 46
        let reveal = min(1, max(0, room / 19))
        guard reveal > 0 else { return }
        var random = seed
        let length = 0.97 + 0.06 * random.next()
        // The engraved ruyi head follows the shoulder of the stone, beside the tied cord.
        // Give the two sides of its shallow cut different light, without tinting the surrounding jade.
        let placement: CGAffineTransform
        if vertical {
            placement = CGAffineTransform(a: 0, b: -length, c: -0.42, d: 0, tx: rect.maxX - 2.35, ty: rect.maxY - 14.4)
        } else {
            placement = CGAffineTransform(a: -length, b: 0, c: 0, d: 0.78, tx: rect.maxX - 12.65, ty: rect.maxY - 4.5)
        }
        let cloud = CGMutablePath()
        cloud.move(to: CGPoint(x: 0, y: -1.1))
        cloud.addCurve(to: CGPoint(x: 7.5, y: -0.35), control1: CGPoint(x: 3.1, y: -2.3), control2: CGPoint(x: 5.65, y: -1.7))
        cloud.addCurve(to: CGPoint(x: 10.1, y: 0.5), control1: CGPoint(x: 8.65, y: 0.5), control2: CGPoint(x: 9.15, y: 0.7))
        cloud.addCurve(to: CGPoint(x: 9.85, y: 2.3), control1: CGPoint(x: 9.55, y: 0.85), control2: CGPoint(x: 9.15, y: 1.75))
        cloud.addCurve(to: CGPoint(x: 12.9, y: 2.05), control1: CGPoint(x: 10.7, y: 3.15), control2: CGPoint(x: 12.0, y: 2.95))
        cloud.addCurve(to: CGPoint(x: 15.6, y: 4.1), control1: CGPoint(x: 13.15, y: 3.45), control2: CGPoint(x: 14.4, y: 4.25))
        cloud.addCurve(to: CGPoint(x: 18.1, y: 1.95), control1: CGPoint(x: 17.0, y: 4.05), control2: CGPoint(x: 17.8, y: 3.2))
        cloud.addCurve(to: CGPoint(x: 21.45, y: 0.75), control1: CGPoint(x: 19.75, y: 2.75), control2: CGPoint(x: 21.5, y: 2.3))
        cloud.addCurve(to: CGPoint(x: 19.05, y: -1.15), control1: CGPoint(x: 21.5, y: -0.65), control2: CGPoint(x: 20.3, y: -1.55))
        cloud.addQuadCurve(to: CGPoint(x: 18.7, y: 0.4), control: CGPoint(x: 17.75, y: -0.8))
        var transform = placement
        guard let carving = cloud.copy(using: &transform) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        stroke(context, path: carving, color: printInk.withAlphaComponent((dark ? 0.48 : 0.24) * reveal), width: 0.82)
        context.translateBy(x: vertical ? -0.42 : 0, y: vertical ? -0.12 : -0.52)
        stroke(context, path: carving, color: lightInk.withAlphaComponent((dark ? 0.36 : 0.65) * reveal), width: 0.58)
    }

    private static func bookFold(_ context: CGContext, in rect: CGRect) {
        let side = min(11, rect.width, rect.height)
        let corner = CGRect(x: rect.maxX - side, y: rect.maxY - side, width: side, height: side)
        let colors = [lightInk.withAlphaComponent(0), lightInk.withAlphaComponent(0.57),
                      printInk.withAlphaComponent(0.32)]
        guard let fold = makeGradient(colors, locations: [0.46, 0.5, 1]) else { return }
        context.saveGState()
        context.clip(to: corner)
        context.drawLinearGradient(fold, start: CGPoint(x: corner.maxX, y: corner.maxY),
                                   end: CGPoint(x: corner.minX, y: corner.minY),
                                   options: [.drawsBeforeStartLocation])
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
        let tone = base(for: style, accent: accent, highlighted: false, legacyPalette: true)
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

    static func labelFont(_ size: CGFloat) -> NSFont {
        let family = L10n.languageTag == "zh-Hant" ? "STSongti-TC-Regular" : "STSongti-SC-Regular"
        return NSFont(name: family, size: size) ?? .systemFont(ofSize: size)
    }

    private static func presentationShape(in rect: CGRect, style: EdgeEarStyle, seed: Seed, vertical: Bool) -> CGPath {
        if style == .jadePlaque { return jadeShape(in: rect, innerRadius: vertical ? 7 : 10) }
        let w = rect.width, h = rect.height
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: h))
        path.addLine(to: CGPoint(x: max(0, w - 3), y: h))
        if style == .ribbonBookmark {
            let neck = min(h * 0.18, 5.2), bite = min(6, h * 0.12)
            let notch = w - min(7.7, w * 0.36)
            for point in [CGPoint(x: w - 0.8, y: h - neck), CGPoint(x: notch, y: h / 2 + bite),
                          CGPoint(x: notch - 0.8, y: h / 2), CGPoint(x: notch, y: h / 2 - bite),
                          CGPoint(x: w - 0.8, y: neck)] { path.addLine(to: point) }
        } else {
            let amplitude: CGFloat = style == .tornPaper ? 3.2 : 1.35
            let count = max(6, Int((h / (style == .tornPaper ? 2.2 : 2.8)).rounded()))
            var random = seed
            for i in 0...count {
                let edge = i == 0 || i == count
                let offset: CGFloat = edge ? 1.1 : (i.isMultiple(of: 2) ? 0.34 : 0) + random.nextPaperEdge() * amplitude
                path.addLine(to: CGPoint(x: max(0.4, w - offset), y: h - 2 - (h - 4) * CGFloat(i) / CGFloat(count)))
            }
        }
        path.addLine(to: CGPoint(x: max(0, w - 3), y: 0))
        path.addLine(to: .zero)
        path.closeSubpath()
        return path
    }

    private static func railShape(in rect: CGRect, style: EdgeEarStyle, seed: Seed) -> CGPath {
        if style == .jadePlaque {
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
            let amplitude: CGFloat = style == .tornPaper ? 2.3 : 1.05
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

    private static func jadeShape(in rect: CGRect, innerRadius: CGFloat) -> CGPath {
        let inner = min(innerRadius, rect.width / 2, rect.height / 2)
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

    private static func base(for style: EdgeEarStyle, accent: NSColor, highlighted: Bool, legacyPalette: Bool = false) -> NSColor {
        let tone: NSColor
        switch style {
        case .tornPaper:
            if legacyPalette {
                tone = mixed(accent, color(0xDFD5C6), 0.41)
            } else {
                // Coloured stock keeps enough bare paper to take dark type, even with a near-black dye.
                let paper = 0.34 + max(0, 0.18 - luminance(accent)) * 1.53
                tone = mixed(accent, printPaper, paper)
            }
        case .ribbonBookmark:
            tone = legacyPalette ? mixed(accent, color(0xC6B8A9), 0.40) : mixed(accent, printInk, 0.22)
        case .watercolorXuan:
            tone = legacyPalette ? canvasBase : printPaper
        case .jadePlaque:
            tone = legacyPalette ? legacyJade(accent) : jadeGround(accent, dark: false)
        }
        let stock = highlighted ? mixed(tone, style == .watercolorXuan ? ivory : accent, 0.14) : tone
        guard style == .ribbonBookmark, !legacyPalette else { return stock }
        // Mid-value custom dyes need either a deeper weave for reversed type or a lighter ground for dark type.
        let value = luminance(stock)
        guard value > 0.13, value < 0.30 else { return stock }
        if value < 0.19 { return mixed(stock, printInk, (value - 0.13) * 3.3) }
        return mixed(stock, printPaper, (0.30 - value) * 2.1)
    }

    private static func jadeGround(_ accent: NSColor, dark: Bool) -> NSColor {
        let brightness = luminance(accent)
        if dark {
            // Very light custom inks need a denser backing when the desktop behind the glass is white.
            let dye = 0.30 - max(0, brightness - 0.28) * 0.27
            return mixed(color(0x111D1D), accent, dye)
        }
        let paper = 0.56 + max(0, 0.075 - brightness) * 1.18
        return mixed(accent, printPaper, paper)
    }

    private static func legacyJade(_ accent: NSColor) -> NSColor {
        guard let rgb = accent.usingColorSpace(.deviceRGB) else { return color(0xE7DFCD) }
        if rgb.saturationComponent < 0.15 { return color(0xE7DFCD) }
        let lightness = rgb.brightnessComponent
        let hue = rgb.hueComponent
        switch hue {
        case 0..<0.10, 0.94...1: return color(0xBB7F6B)
        case 0.10..<0.26: return color(0xDDD6B7)
        case 0.26..<0.49: return color(lightness < 0.57 ? 0x46736A : 0xA7BFA2)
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

    private static func gradient(_ context: CGContext, in rect: CGRect, colors: [NSColor], horizontal: Bool = false,
                                 locations: [CGFloat]? = nil) {
        guard let gradient = makeGradient(colors, locations: locations) else { return }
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

    private static func makeGradient(_ colors: [NSColor], locations: [CGFloat]? = nil) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray,
                   locations: locations)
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

    private static func luminance(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 1 }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    private static func textColor(over background: NSColor, dark: NSColor? = nil, light: NSColor? = nil) -> NSColor {
        let darkInk = dark ?? ink, lightInk = light ?? ivory
        let surface = luminance(background)
        let darkContrast = (surface + 0.05) / (luminance(darkInk) + 0.05)
        let lightContrast = (luminance(lightInk) + 0.05) / (surface + 0.05)
        return darkContrast >= lightContrast ? darkInk : lightInk
    }
}
