import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum EarRenderCheck {
    private static let todo = TodoProgress(completed: 3, total: 5)
    private static let done = TodoProgress(completed: 5, total: 5)
    private static let noteColor = EdgeTabPalette.sample(for: .horizontalWave)
    private static let actionColor = NSColor(srgbRed: 0.64, green: 0.57, blue: 0.75, alpha: 1)
    private static let seed = EdgeTabMaterials.Seed(11)

    static func main() throws {
        precondition(CommandLine.arguments.count == 2, "usage: wp11-ear-render OUTPUT_DIRECTORY")
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for side in EdgeTabSide.allCases {
            checkPaperSurface(side)
            checkPrintPlates(side)
            checkRestingHints(side)
            checkNativePaperStack(side)
        }
        checkPaperInk()
        checkLauncherAppearance()

        for presentation in EdgeEarPresentation.allCases {
            for style in EdgeEarStyle.allCases {
                let rest: [CGImage] = EdgeTabSide.allCases.map { side in
                    let ear = makeEar(presentation, style, side, width: width(presentation, expanded: false))
                    requireOutline(ear, side)
                    return render(ear, wallpaper: nil)
                }
                let expanded: [CGImage] = EdgeTabSide.allCases.map { side in
                    let ear = makeEar(presentation, style, side, width: width(presentation, expanded: true), expanded: true)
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
        jade.render("今日工作", name: "今日工作", color: noteColor, vertical: true,
                    side: .left, style: .jadePlaque, presentation: .verticalSpine)
        precondition(jade.hasNativeMaterialBackdrop, "vertical jade uses the same native backdrop as horizontal jade")
        panel.setContentSize(CGSize(width: 30, height: 98))
        jade.layoutSubtreeIfNeeded()
        let mask = jade.subviews.compactMap { ($0 as? NSVisualEffectView)?.layer?.mask }.first!
        panel.setContentSize(CGSize(width: 42, height: 98))
        jade.layoutSubtreeIfNeeded()
        precondition(mask.frame == jade.bounds && panel.frame.width == 42,
                     "expanded vertical jade fills the widened panel at the original height")
        print("PASS native behind-window visual effect and local outline tracking in one passive panel")
    }

    private static func checkNativePaperStack(_ side: EdgeTabSide) {
        let screen = NSScreen.main!.visibleFrame
        for form in EdgeEarPresentation.allCases {
            let width = form.restWidth
            let height = height(form, compact: false)
            let overlap = EdgeTabLayout.stackOverlap(for: form)
            let anchorX = floor(screen.midX)
            func frame(width: CGFloat, height: CGFloat, y: CGFloat) -> CGRect {
                CGRect(x: side == .left ? anchorX : anchorX - width, y: y, width: width, height: height)
            }
            let upper = frame(width: width, height: height, y: floor(screen.midY))
            let controlWidth = form.widths(isControl: true).rest
            let lower = frame(width: controlWidth, height: 44, y: upper.minY + overlap - 44)
            let tail = frame(width: controlWidth, height: 44, y: lower.minY + overlap - 44)
            let note = EdgeEarSurface(frame: upper)
            let overflow = EdgeEarSurface(frame: lower)
            let launcher = EdgeEarSurface(frame: tail)
            let noteView = makeEar(form, .tornPaper, side, width: width)
            noteView.configureDrop(types: [.string], canReceive: { true })
            let overflowView = EdgeEarView(frame: CGRect(origin: .zero, size: lower.size))
            overflowView.render("+3", name: "更多", color: .systemPink, vertical: false,
                                side: side, style: .tornPaper, presentation: form)
            let launcherView = EdgeEarView(frame: CGRect(origin: .zero, size: tail.size))
            launcherView.renderLauncher(side: side, style: .tornPaper, presentation: form, compact: false)
            note.contentView = noteView
            overflow.contentView = overflowView
            launcher.contentView = launcherView
            let windows = [note, overflow, launcher]
            let numbers = Set(windows.map(\.windowNumber))
            func windowAt(_ point: CGPoint) -> Int {
                // Ignore other apps (and parallel render fixtures) at the same coordinate.
                var hit = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                while hit > 0 && !numbers.contains(hit) {
                    let next = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: hit)
                    if hit == next { break }
                    hit = next
                }
                return hit
            }
            for window in windows { window.orderFrontRegardless() }
            defer { for window in windows { window.orderOut(nil) } }
            let seams = [upper, lower].map { CGPoint(x: anchorX + (side == .left ? 4 : -4), y: $0.minY + overlap / 2) }
            let stacks = [windows, [overflow, note, launcher], [launcher, note, overflow], windows]
            for stack in stacks {
                EdgeEarSurface.orderStack(frontToBack: stack)
                for window in windows { window.display() }
                CATransaction.flush()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
                for point in seams {
                    let painted = stack.filter { window in
                        let p = window.convertPoint(fromScreen: point)
                        return (window.contentView as? EdgeEarView)?.containsDropPoint(p) == true
                    }
                    precondition(painted.count == 2, "both adjacent papers visibly overlap")
                    precondition(windowAt(point) == painted.first?.windowNumber, "native stacking and painted hit agree across note and controls")
                }
            }
            if form == .horizontalDrawer {
                // WindowServer can deliver this corner to the upper rectangular panel.
                noteView.render("上", name: "上", color: noteColor, vertical: false, side: side,
                                style: .jadePlaque, presentation: form)
                let point = CGPoint(x: anchorX + (side == .left ? width - 5 : 5 - width), y: upper.minY + 0.5)
                let local = note.convertPoint(fromScreen: point)
                precondition(!noteView.containsDropPoint(local) && overflowView.containsDropPoint(overflow.convertPoint(fromScreen: point)))
                noteView.paintedEarAt = { screenPoint in
                    windows.first { window in
                        (window.contentView as? EdgeEarView)?.containsDropPoint(window.convertPoint(fromScreen: screenPoint)) == true
                    }?.contentView as? EdgeEarView
                }
                var presses = 0, menus = 0
                overflowView.onPress = { presses += 1 }
                overflowView.onContext = { event in
                    precondition(event.windowNumber == overflow.windowNumber && event.locationInWindow == overflow.convertPoint(fromScreen: point))
                    menus += 1
                }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp, .rightMouseDown] {
                    let event = NSEvent.mouseEvent(with: type, location: local, modifierFlags: [], timestamp: 0,
                                                   windowNumber: note.windowNumber, context: nil, eventNumber: 0,
                                                   clickCount: 1, pressure: 1)!
                    if type == .leftMouseDown { noteView.mouseDown(with: event) }
                    else if type == .leftMouseUp { noteView.mouseUp(with: event) }
                    else { noteView.rightMouseDown(with: event) }
                }
                precondition(presses == 1 && menus == 1, "transparent corner routes the click and menu to the exposed paper")
                noteView.paintedEarAt = nil
                overflowView.onContext = nil
            }
            precondition(noteView.registeredDraggedTypes == [.string] && overflowView.registeredDraggedTypes.isEmpty &&
                         launcherView.registeredDraggedTypes.isEmpty, "sorting does not change drag registration")

        }
        print("PASS \(side.rawValue) native overlapping papers, active promotion and resting order for all four forms")
    }

    private static func checkPaperInk() {
        let swatches = EdgeEarPresentation.allCases.map { EdgeTabPalette.sample(for: $0) }
            + [0xFFF7F5, 0x140B22, 0x1C112A, 0xFFDA2E, 0x969696].map { EdgeTabPalette.sRGB(UInt32($0)) }
        let linear = (0...255).map { value in
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func contrast(_ first: Data, _ second: Data) -> Double {
            var changed: [Double] = []
            for i in stride(from: 0, to: first.count, by: 4) {
                guard first[i] != second[i] || first[i + 1] != second[i + 1] || first[i + 2] != second[i + 2] else { continue }
                func luminance(_ bytes: Data) -> Double {
                    0.2126 * linear[Int(bytes[i])] + 0.7152 * linear[Int(bytes[i + 1])] + 0.0722 * linear[Int(bytes[i + 2])]
                }
                let a = luminance(first), b = luminance(second)
                changed.append((max(a, b) + 0.05) / (min(a, b) + 0.05))
            }
            // Compare two equal-width glyph runs on exactly the same paper. Solid strokes
            // from one fall in the other run's counters, leaving texture and padding identical.
            return changed.count >= 12 ? changed.sorted(by: >)[11] : 0
        }
        for style in EdgeEarStyle.allCases {
            var lowestTitle = Double.infinity, lowestBadge = Double.infinity
            for side in EdgeTabSide.allCases {
                for form in EdgeEarPresentation.allCases {
                    let expanded = form == .horizontalWave || form == .horizontalDrawer
                    for tint in swatches {
                        for dark in style == .jadePlaque ? [false, true] : [false] {
                            let view = EdgeEarView(frame: CGRect(x: 0, y: 0, width: width(form, expanded: expanded),
                                                                height: height(form, compact: false)))
                            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                            for ground in style == .jadePlaque ? [NSColor.black, .white] : [.white] {
                                func sample(_ caption: String, _ progress: TodoProgress) -> Data {
                                    view.render(caption, name: caption, color: tint, vertical: !form.isHorizontal, side: side,
                                                style: style, seed: seed, todoProgress: progress, presentation: form)
                                    view.setPresentationMotion(expanded ? 1 : 0)
                                    return bytes(bitmap(view.bounds.size) { ctx in
                                        ctx.setFillColor(ground.cgColor)
                                        ctx.fill(view.bounds)
                                        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.draw(view.bounds) }
                                    })
                                }
                                let baseline = sample("目目目目", todo)
                                lowestTitle = min(lowestTitle, contrast(baseline, sample("人人人人", todo)))
                                lowestBadge = min(lowestBadge, contrast(baseline, sample("目目目目", .init(completed: 0, total: 8))))
                            }
                        }
                    }
                }
            }
            print(String(format: "Ink on %@, minimum title %.2f, badge %.2f", style.rawValue, lowestTitle, lowestBadge))
            precondition(lowestTitle >= 4.5 && lowestBadge >= 4.5, "small titles and counts need contrast on every ink")
        }
    }

    private static func checkRestingHints(_ side: EdgeTabSide) {
        for style in EdgeEarStyle.allCases {
            func resting(_ caption: String, _ progress: TodoProgress?) -> Data {
                let ear = EdgeEarView(frame: CGRect(x: 0, y: 0, width: 18, height: 38))
                ear.render(caption, name: caption, color: noteColor, vertical: false, side: side,
                           style: style, seed: seed, todoProgress: progress, presentation: .horizontalWave)
                return bytes(render(ear, wallpaper: nil))
            }
            for progress in [nil, todo] {
                let first = resting("甲乙", progress)
                let other = resting("木乙", progress)
                let glyph = stride(from: 0, to: first.count, by: 4).filter { index in
                    (0..<3).contains { abs(Int(first[index + $0]) - Int(other[index + $0])) >= 18 }
                }
                precondition(glyph.count >= 36, "the 18pt ear shows a recognizable first glyph with and without progress")
                precondition(glyph.allSatisfy { (1..<35).contains(($0 / 4) % 36) },
                             "the changed glyph strokes stay inside both edges of the narrow ear")
                precondition(first == resting("甲木", progress), "only the first glyph appears at rest")
            }
            precondition(resting("甲乙", todo) != resting("甲乙", nil), "the compact progress mark remains distinct")
        }
        print("PASS \(side.rawValue) ordinary and to-do hints across all four materials")
    }

    private static func width(_ presentation: EdgeEarPresentation, expanded: Bool) -> CGFloat {
        expanded ? presentation.pullWidth : presentation.restWidth
    }

    private static func checkLauncherAppearance() {
        let frame = CGRect(x: 0, y: 0, width: 84, height: 32)
        let launcher = EdgeEarView(frame: frame)
        launcher.renderLauncher(side: .right, style: .tornPaper, presentation: .horizontalWave, compact: false)
        let expected = EdgeEarView(frame: frame)
        let gold = NSColor(srgbRed: 196/255.0, green: 165/255.0, blue: 116/255.0, alpha: 1)
        expected.render(L10n.text("悬页"), name: "", color: gold, vertical: false, side: .right, style: .tornPaper,
                        seed: .init(71), presentation: .horizontalWave, isLauncher: true)
        for ear in [launcher, expected] { ear.setPresentationMotion(1) }
        precondition(bytes(render(launcher, wallpaper: nil)) == bytes(render(expected, wallpaper: nil)),
                     "expanded launcher carries the localized product name on warm gold")
        precondition(launcher.accessibilityLabel() == L10n.text("悬页全局菜单"))
        print("PASS launcher wordmark, color and accessible menu name")
    }

    private static func checkPaperSurface(_ side: EdgeTabSide) {
        func paper(width: Int, motion: CGFloat) -> CGImage {
            let size = CGSize(width: width, height: 38)
            return bitmap(size) { context in
                let face = EdgeTabMaterials.Face(accent: noteColor, seed: seed, style: .tornPaper,
                    highlighted: false, motion: motion, breath: 0, dark: false, aiOutline: false, dropTint: nil)
                _ = EdgeTabMaterials.drawFace(context, in: CGRect(origin: .zero, size: size), side: side, face: face)
            }
        }
        // Sample a column of the paper itself, with x measured inward from the screen edge.
        func column(_ image: CGImage, _ x: Int) -> [Double] {
            let data = bytes(image)
            let pixelX = side == .left ? x * 2 : image.width - 1 - x * 2
            return (10..<66).map { Double(data[$0 * image.bytesPerRow + pixelX * 4 + 1]) }
        }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }

        let wide = paper(width: 196, motion: 0)
        let active = paper(width: 196, motion: 1)
        precondition(mean(column(wide, 10)) > mean(column(wide, 180)) + 20, "paper lighting follows the attachment")
        let idleGrain = column(wide, 100)
        let narrowGrain = column(paper(width: 160, motion: 0), 100)
        let idleMean = mean(idleGrain), narrowMean = mean(narrowGrain)
        let grainAmplitude = mean(idleGrain.map { abs($0 - idleMean) })
        let grainShift = mean(zip(idleGrain, narrowGrain).map { abs(($0 - idleMean) - ($1 - narrowMean)) })
        precondition(grainAmplitude > 1.2 && grainShift < 1.2, "fine paper grain stays fixed as the window expands")
        func curlEffect(_ distanceFromTip: Int) -> Double {
            let x = 196 - distanceFromTip
            return mean(zip(column(wide, x), column(active, x)).map { abs($0 - $1) })
        }
        precondition(curlEffect(2) > 10 && curlEffect(15) > 3 && curlEffect(17) == 0, "16pt curl at the free edge")
        print("PASS \(side.rawValue) paper lighting, stable grain and 16pt curl")
    }

    private static func checkPrintPlates(_ side: EdgeTabSide) {
        let size = CGSize(width: 160, height: 34)
        for style in [EdgeEarStyle.tornPaper, .watercolorXuan] {
            let face = EdgeTabMaterials.Face(accent: noteColor, seed: seed, style: style,
                highlighted: false, motion: 0, breath: 0, dark: false, aiOutline: false, dropTint: nil)
            func sample(clearance: CGFloat) -> CGImage {
                bitmap(size) { context in
                    _ = EdgeTabMaterials.drawFace(context, in: CGRect(origin: .zero, size: size),
                                                  side: side, face: face, printClearance: clearance)
                }
            }
            let printed = sample(clearance: 48), blank = sample(clearance: 0)
            let inked = bytes(printed), plain = bytes(blank)
            precondition(inked != plain, "the installed \(style) ink plate makes an impression")
            let marginPixels = Int(51 * CGFloat(printed.width) / size.width)
            for row in 0..<printed.height {
                let start = row * printed.bytesPerRow + (side == .left ? 0 : 4 * marginPixels)
                let end = start + 4 * (printed.width - marginPixels)
                precondition(inked[start..<end] == plain[start..<end], "the ink plate stays in the free margin")
            }
        }
    }

    private static func height(_ presentation: EdgeEarPresentation, compact: Bool) -> CGFloat {
        if compact { return 44 }
        switch presentation {
        case .horizontalWave: return 38
        case .horizontalDrawer: return 34
        case .horizontalGlass: return 32
        case .verticalSpine: return 98
        }
    }

    private static func makeEar(_ presentation: EdgeEarPresentation, _ style: EdgeEarStyle, _ side: EdgeTabSide,
                                width: CGFloat, dark: Bool = false, task: TodoProgress? = nil,
                                ai: Bool = false, compact: Bool = false, expanded: Bool = false) -> EdgeEarView {
        let ear = EdgeEarView(frame: CGRect(x: 0, y: 0, width: width, height: height(presentation, compact: compact)))
        ear.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let text = ai ? "提炼要点" : "今日工作"
        ear.render(text, name: text, color: ai ? actionColor : noteColor, vertical: true, side: side, style: style,
                   seed: seed, aiAction: ai, todoProgress: task, presentation: presentation, isAppBound: true,
                   compact: compact)
        let active = expanded || width > self.width(presentation, expanded: false)
        ear.setPresentationMotion(active ? 1 : 0, breath: active && presentation == .horizontalGlass ? 0.78 : 0)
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
            return render(makeEar(presentation, style, side, width: w, dark: dark, task: task, ai: ai, expanded: expanded), wallpaper: nil)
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
                // Translucent jade also includes upright glyphs and binding marks in its alpha.
                // Compare the hit silhouette independently of that foreground ink.
                total += (a[i] > 16) != (b[j] > 16) ? 255 : 0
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
