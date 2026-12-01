import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum TodoRenderCheck {
    private static let progress: [TodoProgress?] = [nil, .init(completed: 3, total: 5), .init(completed: 5, total: 5)]
    private static let names = ["none", "3-of-5", "5-of-5"]
    private static let color = NSColor(srgbRed: 0.60, green: 0.74, blue: 0.54, alpha: 1)
    private static let title = "工作清单"
    private static let seed = EdgeTabMaterials.Seed(4249227)

    static func main() throws {
        precondition(CommandLine.arguments.count == 3, "usage: todo-render OUTPUT_DIRECTORY RESOURCES")
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let resources = Bundle(url: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))!
        let portion = progress[1]!
        for (language, expected): (AppLanguage, String) in [
            (.zhHans, "已完成 3/5 项待办"),
            (.zhHant, "已完成 3/5 項待辦"),
            (.en, "3 of 5 to-dos completed"),
        ] {
            let label = L10n.text(portion.accessibilityMessage, language: language, resources: resources)
            precondition(label == expected, "localized accessibility label: \(label)")
            print("AX \(language.rawValue): \(label)")
        }
        for style in EdgeEarStyle.allCases {
            for side in EdgeTabSide.allCases {
                let width: CGFloat = EdgeTabLayout.earWidth(for: style, minimal: false)
                let frame = CGRect(x: 0, y: 0, width: width, height: 64)
                let ear = EdgeEarView(frame: frame)
                var images: [CGImage] = []
                for (index, state) in progress.enumerated() {
                    ear.render(title, name: title, color: color, vertical: true, side: side, style: style,
                               seed: seed, todoProgress: state)
                    let label = ear.accessibilityLabel()
                    precondition(label == state.map { title + " · " + L10n.text($0.accessibilityMessage) } ?? title)
                    precondition(ear.bounds == frame && !ear.containsDropPoint(NSPoint(x: -1, y: 10)))
                    images.append(render(ear))
                    try write(images[index], name: "\(style.rawValue)-\(side.rawValue)-ear-\(names[index])", at: output)
                }
                precondition(bytes(images[0]) != bytes(images[1]) && bytes(images[1]) != bytes(images[2]))
                precondition(alpha(images[0]) == alpha(images[1]) && alpha(images[1]) == alpha(images[2]),
                             "badge must stay within material silhouette \(style) \(side)")

                let compactFrame = CGRect(x: 0, y: 0, width: 12, height: 44)
                let compact = EdgeEarView(frame: compactFrame)
                compact.render("", name: title, color: color, vertical: false, side: side, style: style, seed: seed)
                let compactBefore = render(compact)
                compact.setTodoProgress(portion)
                precondition(bytes(compactBefore) == bytes(render(compact)), "compact remains a plain strip")
                precondition(compact.accessibilityLabel()?.contains(L10n.text(portion.accessibilityMessage)) == true)
                compact.setTodoProgress(nil)
                precondition(compact.accessibilityLabel() == title)
            }
            for dark in [false, true] {
                let frame = CGRect(x: 0, y: 0, width: 280, height: 225)
                let card = EdgeSummaryView(frame: frame, title: title, summary: "先整理资料，再核对截图。",
                                           accent: color, side: .right, style: style)
                card.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let panel = EdgePreviewSurface(frame: frame)
                panel.contentView = card
                precondition(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
                let idleLabel = card.accessibilityLabel()
                var images: [CGImage] = []
                for (index, state) in progress.enumerated() {
                    card.todoProgress = state
                    let progressLabel = state.map { " · " + L10n.text($0.accessibilityMessage) } ?? ""
                    precondition(card.accessibilityLabel() == (idleLabel ?? "") + progressLabel)
                    images.append(render(card))
                    try write(images[index], name: "\(style.rawValue)-peek-\(dark ? "dark" : "light")-\(names[index])", at: output)
                }
                precondition(bytes(images[0]) != bytes(images[1]) && bytes(images[1]) != bytes(images[2]))
                card.todoProgress = nil
                precondition(bytes(images[0]) == bytes(render(card)) && card.accessibilityLabel() == idleLabel)
            }
            print("PASS \(style.rawValue) · 2 sides, 2 canvas appearances, 3 progress states, compact pixel equality")
        }
    }

    private static func render(_ view: NSView) -> CGImage {
        let width = Int(view.bounds.width) * 2
        let height = Int(view.bounds.height) * 2
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.draw(view.bounds) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    private static func bytes(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }

    private static func alpha(_ image: CGImage) -> [UInt8] {
        let pixels = bytes(image)
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    private static func write(_ image: CGImage, name: String, at output: URL) throws {
        let url = output.appendingPathComponent(name + ".png")
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
    }
}
