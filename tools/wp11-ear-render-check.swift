import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum EarRenderCheck {
    private static let todo = TodoProgress(completed: 3, total: 5)
    private static let done = TodoProgress(completed: 5, total: 5)
    private static let noteColor = NSColor(srgbRed: 0.62, green: 0.73, blue: 0.58, alpha: 1)
    private static let actionColor = NSColor(srgbRed: 0.64, green: 0.57, blue: 0.75, alpha: 1)
    private static let seed = EdgeTabMaterials.Seed(11)

    static func main() throws {
        precondition(CommandLine.arguments.count == 2, "usage: wp11-ear-render OUTPUT_DIRECTORY")
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared

        for presentation in EdgeEarPresentation.allCases {
            for style in EdgeEarStyle.allCases {
                let rest: [CGImage] = EdgeTabSide.allCases.map { side in
                    let ear = makeEar(presentation, style, side, width: width(presentation, expanded: false))
                    requireOutline(ear, side)
                    return render(ear, wallpaper: nil)
                }
                let expanded: [CGImage] = EdgeTabSide.allCases.map { side in
                    let ear = makeEar(presentation, style, side, width: width(presentation, expanded: true))
                    requireOutline(ear, side)
                    return render(ear, wallpaper: nil)
                }
                precondition(mirroredAlphaError(rest[0], rest[1]) < 0.01, "mirrored resting \(style) \(presentation)")
                precondition(mirroredAlphaError(expanded[0], expanded[1]) < 0.01,
                             "mirrored expanded \(style) \(presentation)")
                for side in EdgeTabSide.allCases {
                    let ear = makeEar(presentation, style, side, width: 12, compact: true)
                    let noProgress = render(ear, wallpaper: nil)
                    ear.setTodoProgress(todo)
                    precondition(bytes(noProgress) == bytes(render(ear, wallpaper: nil)), "compact is a pure color strip")
                    for dark in [false, true] {
                        let image = board(presentation, style, side, dark: dark)
                        let light = dark ? "dark-wallpaper" : "light-wallpaper"
                        try write(image, to: directory.appendingPathComponent(
                            "\(presentation.rawValue)-\(style.rawValue)-\(side.rawValue)-\(light).png"))
                    }
                }
                for dark in [false, true] {
                    let active = makeEar(presentation, style, .left, width: width(presentation, expanded: true),
                                         dark: dark, task: todo)
                    let before = render(active, wallpaper: nil)
                    active.setTodoProgress(done)
                    precondition(bytes(before) != bytes(render(active, wallpaper: nil)), "completed progress pixels")
                    if presentation == .horizontalGlass {
                        let illuminated = render(active, wallpaper: nil)
                        active.setPresentationMotion(1)
                        precondition(bytes(illuminated) != bytes(render(active, wallpaper: nil)),
                                     "only supplied motion phase adds the C breathing highlight")
                    }
                }
                print("PASS \(presentation.rawValue) \(style.rawValue) · 4 wallpaper boards, mirrored hit outline, compact no text")
            }
        }
        let panel = EdgeEarSurface(frame: CGRect(x: 100, y: 100, width: 120, height: 32))
        let jade = makeEar(.horizontalGlass, .jadePlaque, .left, width: 120)
        panel.contentView = jade
        precondition(jade.hasNativeMaterialBackdrop && panel.frame.width == 120 &&
                     !panel.canBecomeKey && !panel.canBecomeMain, "native Jade blur is confined to passive ear")
        var crossings: [Bool] = []
        jade.onRailHover = { crossings.append($0) }
        func move(_ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 0, pressure: 0)!
            jade.mouseMoved(with: event)
        }
        move(CGPoint(x: 119.9, y: 31.9))
        move(CGPoint(x: 8, y: 20))
        move(CGPoint(x: 9, y: 20))
        move(CGPoint(x: 119.9, y: 31.9))
        precondition(crossings == [true, false], "the same-window tracking samples must cross the real silhouette")
        jade.render("今日工作", name: "今日工作", color: noteColor, vertical: false,
                    side: .left, style: .watercolorXuan, presentation: .horizontalGlass)
        precondition(!jade.hasNativeMaterialBackdrop, "hot switch removes native blur from paper")
        print("PASS native behind-window visual effect and local outline tracking in one passive panel")
    }

    private static func width(_ presentation: EdgeEarPresentation, expanded: Bool) -> CGFloat {
        switch presentation {
        case .horizontalWave: return expanded ? 196 : 18
        case .horizontalDrawer: return expanded ? 196 : 128
        case .horizontalGlass: return expanded ? 188 : 120
        case .verticalSpine: return expanded ? 36 : 30
        }
    }

    private static func height(_ presentation: EdgeEarPresentation, compact: Bool) -> CGFloat {
        if compact { return 44 }
        switch presentation {
        case .horizontalWave: return 38
        case .horizontalDrawer: return 34
        case .horizontalGlass: return 32
        case .verticalSpine: return 64
        }
    }

    private static func makeEar(_ presentation: EdgeEarPresentation, _ style: EdgeEarStyle, _ side: EdgeTabSide,
                                width: CGFloat, dark: Bool = false, task: TodoProgress? = nil,
                                ai: Bool = false, compact: Bool = false) -> EdgeEarView {
        let ear = EdgeEarView(frame: CGRect(x: 0, y: 0, width: width, height: height(presentation, compact: compact)))
        ear.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let text = ai ? "提炼要点" : "今日工作"
        ear.render(text, name: text, color: ai ? actionColor : noteColor, vertical: true, side: side, style: style,
                   seed: seed, aiAction: ai, todoProgress: task, presentation: presentation, isAppBound: true,
                   compact: compact)
        let expanded = width > self.width(presentation, expanded: false)
        ear.setPresentationMotion(expanded ? 1 : 0, breath: expanded && presentation == .horizontalGlass ? 0.8 : 0)
        return ear
    }

    private static func requireOutline(_ ear: EdgeEarView, _ side: EdgeTabSide) {
        let w = ear.bounds.width
        let h = ear.bounds.height
        let x = side == .left ? 3.5 : w - 3.5
        precondition(ear.containsDropPoint(CGPoint(x: x, y: h / 2)), "visible spine accepts a drop")
        precondition(!ear.containsDropPoint(CGPoint(x: -1, y: h / 2)) &&
                     !ear.containsDropPoint(CGPoint(x: w, y: h / 2)), "nothing outside panel receives a drop")
        let cornerX = side == .left ? w - 0.15 : 0.15
        precondition(!ear.containsDropPoint(CGPoint(x: cornerX, y: h - 0.05)), "transparent corner does not accept a drop")
    }

    private static func board(_ presentation: EdgeEarPresentation, _ style: EdgeEarStyle, _ side: EdgeTabSide,
                              dark: Bool) -> CGImage {
        let size = CGSize(width: 340, height: 354)
        let states = [(false, false, todo), (true, false, todo), (true, false, done), (true, true, nil)]
        let shots = states.map { expanded, ai, task in
            let w = width(presentation, expanded: expanded)
            return render(makeEar(presentation, style, side, width: w, dark: dark, task: task, ai: ai), wallpaper: nil)
        }
        return bitmap(size) { context in
            paintWallpaper(context, size: size, dark: dark)
            let title = presentation.rawValue + " / " + style.rawValue
            let foreground = dark ? NSColor(srgbRed: 0.93, green: 0.88, blue: 0.80, alpha: 1) : .darkGray
            (title as NSString).draw(at: CGPoint(x: 24, y: 322), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: foreground,
            ])
            let captions = ["静止 · 3/5", "展开 · 3/5", "展开 · 5/5", "AI 动作"]
            let bezel: CGFloat = 16
            for (index, image) in shots.enumerated() {
                let imageSize = CGSize(width: image.width / 2, height: image.height / 2)
                let left = side == .left ? bezel : size.width - bezel - imageSize.width
                let top = CGFloat(300 - index * 73)
                let frame = CGRect(x: left, y: top - imageSize.height, width: imageSize.width, height: imageSize.height)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -2), blur: 9,
                                  color: NSColor.black.withAlphaComponent(0.24).cgColor)
                context.draw(image, in: frame)
                context.restoreGState()
                let caption = captions[index] as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10), .foregroundColor: foreground.withAlphaComponent(0.8),
                ]
                let labelWidth = caption.size(withAttributes: attrs).width
                let x = side == .left ? size.width - labelWidth - 24 : 24
                caption.draw(at: CGPoint(x: x, y: top - 20), withAttributes: attrs)
            }
        }
    }

    private static func paintWallpaper(_ context: CGContext, size: CGSize, dark: Bool) {
        let colors = dark ? [0x18221F, 0x334945, 0x1B2732] : [0xE0EAE5, 0xD3DED7, 0xF0E5D4]
        let nativeColors = colors.map {
            NSColor(srgbRed: CGFloat(($0 >> 16) & 255) / 255, green: CGFloat(($0 >> 8) & 255) / 255,
                    blue: CGFloat($0 & 255) / 255, alpha: 1).cgColor
        }
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: nativeColors as CFArray, locations: [0, 0.6, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
    }

    private static func render(_ view: NSView, wallpaper: Bool?) -> CGImage {
        bitmap(view.bounds.size) { context in
            if let wallpaper { paintWallpaper(context, size: view.bounds.size, dark: wallpaper) }
            view.effectiveAppearance.performAsCurrentDrawingAppearance { view.draw(view.bounds) }
        }
    }

    private static func bitmap(_ size: CGSize, _ draw: (CGContext) -> Void) -> CGImage {
        let width = Int(size.width) * 2
        let height = Int(size.height) * 2
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        draw(ctx)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    private static func bytes(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }

    private static func mirroredAlphaError(_ left: CGImage, _ right: CGImage) -> Double {
        let a = bytes(left)
        let b = bytes(right)
        var total = 0
        for row in 0..<left.height {
            for col in 0..<left.width {
                let i = row * left.bytesPerRow + col * 4 + 3
                let j = row * right.bytesPerRow + (right.width - 1 - col) * 4 + 3
                total += abs(Int(a[i]) - Int(b[j]))
            }
        }
        return Double(total) / Double(left.width * left.height * 255)
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
    }
}
