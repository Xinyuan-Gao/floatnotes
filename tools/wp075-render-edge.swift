import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum EdgeRenderCheck {
    static let scale = 2
    static let sample = UUID(uuidString: "F32074D1-D1D2-4D72-AF0F-AA16E2080227")!
    static let alternate = UUID(uuidString: "81E24A2C-CA4F-47D5-BDD8-2B472EC7F76C")!
    static let accents: [NSColor] = [
        .init(srgbRed: 0.60, green: 0.74, blue: 0.54, alpha: 1),
        .init(srgbRed: 0.71, green: 0.44, blue: 0.35, alpha: 1),
        .init(srgbRed: 0.43, green: 0.59, blue: 0.72, alpha: 1),
        .init(srgbRed: 0.24, green: 0.47, blue: 0.33, alpha: 1),
    ]

    struct Frame {
        let image: CGImage
        let bytes: Data
        let row: Int

        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[y * row + x * 4 + 3] }

        var inwardReach: Int {
            (0..<image.width).filter { x in
                (0..<image.height).contains { alpha(x, $0) > 160 }
            }.max() ?? -1
        }

        func mirrorError(other: Self) -> Double {
            precondition(image.width == other.image.width && image.height == other.image.height)
            var sum = 0
            for y in 0..<image.height {
                for x in 0..<image.width {
                    sum += abs(Int(alpha(x, y)) - Int(other.alpha(image.width - x - 1, y)))
                }
            }
            return Double(sum) / Double(image.width * image.height * 255)
        }
    }

    static func main() throws {
        guard CommandLine.arguments.count == 2 else { preconditionFailure("usage: wp075-render-edge OUTPUT_DIRECTORY") }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        var comparison: [[Frame]] = []
        for (index, style) in EdgeEarStyle.allCases.enumerated() {
            let accent = accents[index]
            var images: [Frame] = []
            for side in EdgeTabSide.allCases {
                let name = "\(style.rawValue)-\(side.rawValue)"
                let rest = draw(ear(side: side, style: style, color: accent))
                let hover = draw(ear(side: side, style: style, color: accent, hover: true))
                try write(rest, at: directory.appendingPathComponent("\(name)-rest.png"))
                try write(hover, at: directory.appendingPathComponent("\(name)-hover.png"))
                images += [rest, hover]
            }
            let errorRest = images[0].mirrorError(other: images[2])
            let errorHover = images[1].mirrorError(other: images[3])
            precondition(errorRest < 0.009 && errorHover < 0.009, "mirrored silhouette differs: \(style)")
            let travel = Double(images[1].inwardReach - images[0].inwardReach) / Double(scale)
            precondition((4...6).contains(travel), "hover never leaves its window and extends 4–6 pt: \(style), \(travel)")
            precondition(images[0].bytes == draw(ear(side: .left, style: style, color: accent)).bytes,
                         "same seed is deterministic")
            for (caption, filename) in [("+4", "overflow"), ("+", "launcher")] {
                let compact = ear(side: .right, style: style, color: accent, caption: caption, vertical: false)
                try write(draw(compact), at: directory.appendingPathComponent("\(style.rawValue)-\(filename).png"))
            }
            for dark in [false, true] {
                for side in EdgeTabSide.allCases {
                    let card = summary(side: side, style: style, color: accent, dark: dark)
                    let image = draw(card)
                    try write(image, at: directory.appendingPathComponent("\(style.rawValue)-\(side.rawValue)-peek-\(dark ? "dark" : "light").png"))
                    if side == .left { images.append(image) }
                }
            }
            precondition(images[4].bytes != images[5].bytes, "dark mode must change actual card pixels")
            comparison.append(images)
            print("\(style.rawValue): 4 rails + launcher + overflow + 4 cards, mirror error \(errorRest)/\(errorHover); extension \(travel) pt")
        }

        let style: EdgeEarStyle = .tornPaper
        let withSpaces = draw(ear(side: .right, style: style, color: accents[0], caption: "  测试  1 "))
        let withoutSpaces = draw(ear(side: .right, style: style, color: accents[0], caption: "测试1"))
        precondition(withSpaces.bytes == withoutSpaces.bytes, "whitespace cannot introduce a visual row")
        precondition(withSpaces.bytes != draw(ear(side: .right, style: style, color: accents[0],
                                                   caption: "测试1", seed: alternate)).bytes, "tab IDs vary the paper fibers and edge")
        let timed = ear(side: .left, style: style, color: accents[0])
        let frameBefore = timed.bounds
        let idle = draw(timed)
        let startTime = ProcessInfo.processInfo.systemUptime
        timed.setHovered(true, animated: true)
        precondition(draw(timed).bytes == idle.bytes, "motion starts at the resting frame")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.07))
        let mid = draw(timed)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        let end = draw(timed)
        let elapsed = ProcessInfo.processInfo.systemUptime - startTime
        precondition(mid.inwardReach >= idle.inwardReach && mid.bytes != idle.bytes && mid.bytes != end.bytes,
                     "drawing progresses before reaching hover endpoint")
        precondition(timed.bounds == frameBefore && end.bytes == comparison[0][1].bytes,
                     "drawn extension never alters bounds")
        try write(contactSheet(comparison), at: directory.appendingPathComponent("WP07.5-paper-edge-comparison.png"))
        print(String(format: "PASS spaces, distinct seeded fiber geometry, timed hover, unchanged view frame (sample window %.3fs)", elapsed))
    }

    private static func ear(side: EdgeTabSide, style: EdgeEarStyle, color: NSColor, hover: Bool = false,
                            caption: String = "测试 1", vertical: Bool = true, seed: UUID = sample) -> EdgeEarView {
        let width = EdgeTabLayout.earWidth(for: style, minimal: false)
        let frame = NSRect(x: 0, y: 0, width: width, height: 64)
        let view = EdgeEarView(frame: frame)
        view.appearance = NSAppearance(named: .aqua)
        view.render(caption, name: "Synthetic note", color: color, vertical: vertical, side: side,
                    style: style, seed: .init(seed))
        view.setHovered(hover, animated: false)
        return view
    }

    private static func summary(side: EdgeTabSide, style: EdgeEarStyle, color: NSColor, dark: Bool) -> EdgeSummaryView {
        let frame = NSRect(x: 0, y: 0, width: 280, height: 225)
        let view = EdgeSummaryView(frame: frame, title: "周报 · 05.12",
                                   summary: "这是一段用于验收的摘要。下午整理图稿，把观察与推断分开记下。\n\n留一段空白，让新的线索有地方落下。",
                                   accent: color, side: side, style: style)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        precondition(view.subviews.isEmpty, "peek never mounts the editor")
        return view
    }

    private static func draw(_ view: NSView) -> Frame {
        makeFrame(size: view.bounds.size) { _ in
            if let appearance = view.appearance {
                appearance.performAsCurrentDrawingAppearance { view.draw(view.bounds) }
            } else {
                view.draw(view.bounds)
            }
        }
    }

    private static func makeFrame(size: CGSize, draw: (CGContext) -> Void) -> Frame {
        let width = Int(size.width) * scale
        let height = Int(size.height) * scale
        let row = width * 4
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        return Frame(image: context.makeImage()!, bytes: Data(bytes: context.data!, count: row * height), row: row)
    }

    private static func write(_ frame: Frame, at url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, frame.image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func contactSheet(_ rows: [[Frame]]) -> Frame {
        makeFrame(size: CGSize(width: 1080, height: 1140)) { ctx in
            NSColor(srgbRed: 0.95, green: 0.928, blue: 0.89, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 1080, height: 1140).fill()
            let sizes: [CGFloat] = [1, 1, 1, 1, 0.84, 0.84]
            let x: [CGFloat] = [238, 298, 398, 458, 543, 803]
            let label: [(String, CGFloat)] = [("LEFT EDGE", 239), ("RIGHT EDGE", 398), ("LIGHT PEEK", 543), ("DARK PEEK", 803)]
            let name = ["手撕彩纸", "燕尾书签", "水彩宣纸", "温润玉牌"]
            let detail = ["Torn Paper", "Ribbon Bookmark", "Watercolor Xuan", "Jade Plaque"]
            let ink = NSColor(srgbRed: 0.17, green: 0.15, blue: 0.13, alpha: 1)
            func title(_ text: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, muted: Bool = false) {
                (text as NSString).draw(at: CGPoint(x: x, y: y),
                                       withAttributes: [.font: font, .foregroundColor: ink.withAlphaComponent(muted ? 0.61 : 1)])
            }
            title("侧边索引标签", 34, 1072, EdgeTabMaterials.serif("侧边索引标签", size: 32, headline: true))
            title("WP07.5  /  RESTING AND HOVER  /  2× APPKIT RENDER",
                  36, 1047, .monospacedSystemFont(ofSize: 10.5, weight: .regular), muted: true)
            for (text, left) in label {
                title(text, left, 1002, .monospacedSystemFont(ofSize: 10.5, weight: .medium), muted: true)
            }
            for (index, row) in rows.enumerated() {
                let y = CGFloat(785 - 241 * index)
                ctx.setStrokeColor(ink.withAlphaComponent(0.14).cgColor)
                ctx.move(to: CGPoint(x: 36, y: y - 19))
                ctx.addLine(to: CGPoint(x: 1040, y: y - 19))
                ctx.strokePath()
                title(name[index], 36, y + 106, EdgeTabMaterials.serif(name[index], size: 20, headline: true))
                title(detail[index], 36, y + 86, EdgeTabMaterials.serif(detail[index], size: 14), muted: true)
                for (imageIndex, image) in row.enumerated() {
                    let factor = sizes[imageIndex] / CGFloat(scale)
                    let rect = CGRect(x: x[imageIndex], y: y + (imageIndex < 4 ? 66 : 0),
                                      width: CGFloat(image.image.width) * factor, height: CGFloat(image.image.height) * factor)
                    ctx.saveGState()
                    ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 7, color: ink.withAlphaComponent(0.23).cgColor)
                    ctx.draw(image.image, in: rect)
                    ctx.restoreGState()
                    if imageIndex < 4 {
                        title(imageIndex.isMultiple(of: 2) ? "Rest" : "Hover", x[imageIndex], y + 50,
                              .systemFont(ofSize: 10), muted: true)
                    }
                }
            }
        }
    }
}
