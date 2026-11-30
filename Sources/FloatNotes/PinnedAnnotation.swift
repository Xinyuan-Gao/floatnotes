import AppKit

struct PinnedAnnotation {
    enum Tool: Int, CaseIterable {
        case rectangle, arrow, highlighter, mosaic

        var title: String {
            switch self {
            case .rectangle: return "矩形框"
            case .arrow: return "箭头"
            case .highlighter: return "半透明荧光笔"
            case .mosaic: return "像素马赛克"
            }
        }

        var symbol: String {
            switch self {
            case .rectangle: return "rectangle"
            case .arrow: return "arrow.up.right"
            case .highlighter: return "highlighter"
            case .mosaic: return "square.grid.3x3.fill"
            }
        }
    }

    enum Ink: Int, CaseIterable {
        case red, yellow, blue, green

        var title: String {
            switch self {
            case .red: return "红色"
            case .yellow: return "暖黄色"
            case .blue: return "蓝色"
            case .green: return "绿色"
            }
        }

        var color: NSColor {
            switch self {
            case .red: return NSColor(srgbRed: 0.96, green: 0.23, blue: 0.24, alpha: 1)
            case .yellow: return NSColor(srgbRed: 1, green: 0.72, blue: 0.05, alpha: 1)
            case .blue: return NSColor(srgbRed: 0.13, green: 0.39, blue: 0.98, alpha: 1)
            case .green: return NSColor(srgbRed: 0.11, green: 0.60, blue: 0.32, alpha: 1)
            }
        }

        var next: Ink { Self.allCases[(rawValue + 1) % Self.allCases.count] }
    }

    let tool: Tool
    let color: Ink
    // Quartz coordinates normalized to the original image, with the origin at bottom left.
    private(set) var points: [CGPoint]
    private var mosaic: (image: CGImage, bounds: CGRect)?

    init(tool: Tool, color: Ink, points: [CGPoint]) {
        self.tool = tool
        self.color = color
        self.points = points
    }

    mutating func extend(to point: CGPoint) {
        if tool == .highlighter || points.count == 1 {
            if points.last != point { points.append(point) }
        } else {
            points[points.count - 1] = point
        }
    }

    var isDrawable: Bool {
        guard let first = points.first, let last = points.last, points.count > 1 else { return false }
        switch tool {
        case .rectangle, .mosaic:
            return abs(first.x - last.x) > 0.003 && abs(first.y - last.y) > 0.003
        case .arrow:
            return hypot(first.x - last.x, first.y - last.y) > 0.008
        case .highlighter:
            return true
        }
    }

    mutating func prepareMosaic(from original: CGImage) {
        guard tool == .mosaic, isDrawable else {
            mosaic = nil
            return
        }
        let width = CGFloat(original.width)
        let height = CGFloat(original.height)
        let area = Self.project(region, into: CGRect(x: 0, y: 0, width: width, height: height))
        let crop = CGRect(x: area.minX, y: height - area.maxY, width: area.width, height: area.height).integral
        let pixelSize = max(5, (min(width, height) * 0.035).rounded())
        let columns = max(1, Int((crop.width / pixelSize).rounded()))
        let rows = max(1, Int((crop.height / pixelSize).rounded()))
        guard let fragment = original.cropping(to: crop),
              let context = Self.bitmap(width: columns, height: rows) else {
            mosaic = nil
            return
        }
        context.interpolationQuality = .high
        context.draw(fragment, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let image = context.makeImage() else { return }
        let pixelBounds = CGRect(x: crop.minX / width, y: 1 - crop.maxY / height,
                                 width: crop.width / width, height: crop.height / height)
        mosaic = (image, pixelBounds)
    }

    func draw(in target: CGRect, context: CGContext) {
        guard isDrawable, let first = points.first, let last = points.last else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: target)
        if tool == .mosaic {
            guard let mosaic else { return }
            context.clip(to: Self.project(region, into: target))
            context.interpolationQuality = .none
            context.draw(mosaic.image, in: Self.project(mosaic.bounds, into: target))
            return
        }

        let unit = min(target.width, target.height)
        let ink = color.color
        context.setStrokeColor(ink.cgColor)
        context.setLineWidth(unit * 0.013)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        let start = Self.project(first, into: target)
        let end = Self.project(last, into: target)
        switch tool {
        case .rectangle:
            context.addRect(Self.project(region, into: target))
        case .arrow:
            let angle = atan2(end.y - start.y, end.x - start.x)
            let length = min(unit * 0.085, hypot(end.x - start.x, end.y - start.y) * 0.5)
            context.move(to: start)
            context.addLine(to: end)
            for offset in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                context.move(to: end)
                context.addLine(to: CGPoint(x: end.x - length * cos(angle + offset),
                                            y: end.y - length * sin(angle + offset)))
            }
        case .highlighter:
            context.setStrokeColor(ink.withAlphaComponent(0.40).cgColor)
            context.setLineWidth(unit * 0.063)
            context.move(to: start)
            for index in 1..<(points.count - 1) {
                let previous = Self.project(points[index], into: target)
                let next = Self.project(points[index + 1], into: target)
                let midpoint = CGPoint(x: (previous.x + next.x) / 2, y: (previous.y + next.y) / 2)
                context.addQuadCurve(to: midpoint, control: previous)
            }
            context.addLine(to: end)
        case .mosaic: return
        }
        context.strokePath()
    }

    static func composite(_ original: CGImage, annotations: [PinnedAnnotation]) -> CGImage? {
        if annotations.isEmpty { return original }
        guard let context = bitmap(width: original.width, height: original.height) else { return nil }
        let target = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        context.draw(original, in: target)
        for annotation in annotations { annotation.draw(in: target, context: context) }
        return context.makeImage()
    }

    private var region: CGRect {
        guard let start = points.first, let end = points.last else { return .zero }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    private static func project(_ point: CGPoint, into target: CGRect) -> CGPoint {
        CGPoint(x: target.minX + point.x * target.width, y: target.minY + point.y * target.height)
    }

    private static func project(_ rectangle: CGRect, into target: CGRect) -> CGRect {
        CGRect(origin: project(rectangle.origin, into: target),
               size: CGSize(width: rectangle.width * target.width, height: rectangle.height * target.height))
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: colorSpace,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
