import AppKit
import CoreImage

struct PinnedAnnotation {
    enum Tool: Int, CaseIterable {
        case rectangle, arrow, highlighter, mosaic, text

        var title: String {
            switch self {
            case .rectangle: return "图形"
            case .arrow: return "箭头"
            case .highlighter: return "画笔"
            case .mosaic: return "马赛克"
            case .text: return "文字"
            }
        }

        var symbol: String {
            switch self {
            case .rectangle: return "rectangle"
            case .arrow: return "arrow.up.right"
            case .highlighter: return "highlighter"
            case .mosaic: return "square.grid.3x3.fill"
            case .text: return "textformat"
            }
        }

        var styles: [Style] {
            switch self {
            case .rectangle: return [.rectangle, .roundedRectangle, .ellipse, .dashedRectangle]
            case .arrow: return [.solidArrow, .lineArrow, .line]
            case .highlighter: return [.highlighter, .pen]
            case .mosaic: return [.pixelate, .blur]
            case .text: return [.plainText, .outlinedText, .labelText]
            }
        }
    }

    enum Style: CaseIterable {
        case rectangle, roundedRectangle, ellipse, dashedRectangle
        case solidArrow, lineArrow, line
        case highlighter, pen
        case pixelate, blur
        case plainText, outlinedText, labelText

        var title: String {
            switch self {
            case .rectangle: return "空心矩形"
            case .roundedRectangle: return "圆角矩形"
            case .ellipse: return "椭圆"
            case .dashedRectangle: return "虚线矩形"
            case .solidArrow: return "实心锥形箭头"
            case .lineArrow: return "细线折线箭头"
            case .line: return "直线"
            case .highlighter: return "半透明荧光笔"
            case .pen: return "实心自由画笔"
            case .pixelate: return "像素马赛克"
            case .blur: return "高斯模糊"
            case .plainText: return "纯文字"
            case .outlinedText: return "描边字"
            case .labelText: return "底色标签"
            }
        }
    }

    enum Ink: Int, CaseIterable {
        case red, yellow, green, blue, black, white

        var title: String {
            switch self {
            case .red: return "红色"
            case .yellow: return "橙黄色"
            case .green: return "绿色"
            case .blue: return "蓝色"
            case .black: return "黑色"
            case .white: return "白色"
            }
        }

        var color: NSColor {
            switch self {
            case .red: return NSColor(srgbRed: 0.96, green: 0.23, blue: 0.24, alpha: 1)
            case .yellow: return NSColor(srgbRed: 1, green: 0.72, blue: 0.05, alpha: 1)
            case .green: return NSColor(srgbRed: 0.11, green: 0.60, blue: 0.32, alpha: 1)
            case .blue: return NSColor(srgbRed: 0.13, green: 0.39, blue: 0.98, alpha: 1)
            case .black: return NSColor(srgbRed: 0.07, green: 0.09, blue: 0.12, alpha: 1)
            case .white: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            }
        }

        var contrastingColor: NSColor {
            switch self {
            case .red, .green, .blue, .black: return .white
            case .yellow, .white: return .black
            }
        }
    }

    struct Options: Equatable {
        var style: Style
        var weight = 1
        var ink: Ink = .red
        var fontFamily = "system"
        fileprivate let sourceSize: CGSize

        init(tool: Tool, sourceSize: CGSize) {
            style = tool.styles[0]
            self.sourceSize = sourceSize
        }

        fileprivate var mosaicScale: CGFloat {
            let widths: [CGFloat] = [0.65, 1, 1.65]
            return widths[min(max(0, weight), widths.count - 1)]
        }

        fileprivate var strokeScale: CGFloat {
            let widths: [CGFloat] = [0.55, 1, 1.75]
            return widths[min(max(0, weight), widths.count - 1)]
        }

        fileprivate var referenceLength: CGFloat {
            let shortSide = min(sourceSize.width, sourceSize.height)
            return min(max(sourceSize.width, sourceSize.height), 2 * shortSide)
        }

        // Clamp against source pixels before projecting into the preview or the export.
        fileprivate func targetScale(in target: CGRect) -> CGFloat {
            min(target.width / sourceSize.width, target.height / sourceSize.height)
        }

        func textFont(in target: CGRect) -> NSFont {
            let scales: [CGFloat] = [0.015, 0.021, 0.029, 0.042]
            let scale = scales[min(max(0, weight), scales.count - 1)]
            let textReference = min(max(referenceLength, 650), 2_300)
            return FontCatalog.nativeFont(for: fontFamily, size: textReference * scale * targetScale(in: target))
        }

        func textInsets(in target: CGRect) -> CGSize {
            let size = textFont(in: target).pointSize
            switch style {
            case .labelText: return CGSize(width: size * 0.28, height: size * 0.14)
            case .outlinedText: return CGSize(width: size * 0.09, height: size * 0.09)
            default: return .zero
            }
        }

        func textCornerRadius(in target: CGRect) -> CGFloat {
            style == .labelText ? textFont(in: target).pointSize * 0.22 : 0
        }

        var textBackgroundColor: NSColor? {
            style == .labelText ? ink.color : nil
        }

        func textAttributes(in target: CGRect) -> [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            var attributes: [NSAttributedString.Key: Any] = [
                .font: textFont(in: target),
                .foregroundColor: style == .labelText ? ink.contrastingColor : ink.color,
                .paragraphStyle: paragraph
            ]
            if style == .outlinedText {
                attributes[.strokeColor] = ink.contrastingColor
                attributes[.strokeWidth] = -6
            }
            return attributes
        }

        func textContentSize(_ text: String, in target: CGRect, maximumWidth: CGFloat) -> CGSize {
            textLayout(text, in: target, maximumWidth: maximumWidth).size
        }

        fileprivate func textLayout(_ text: String, in target: CGRect, maximumWidth: CGFloat) -> TextLayout {
            let value = NSAttributedString(string: text, attributes: textAttributes(in: target))
            return TextLayout(value, maximumWidth: maximumWidth)
        }
    }

    private static let blurContext = CIContext(options: [.cacheIntermediates: false])

    fileprivate struct TextLayout {
        private let storage: NSTextStorage
        private let layout = NSLayoutManager()
        private let container: NSTextContainer

        init(_ value: NSAttributedString, maximumWidth: CGFloat) {
            storage = NSTextStorage(attributedString: value)
            container = NSTextContainer(containerSize: CGSize(width: max(1, maximumWidth),
                                                             height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
        }

        var size: CGSize {
            let measured = layout.usedRect(for: container).size
            return CGSize(width: ceil(measured.width), height: ceil(measured.height))
        }

        func draw(at origin: CGPoint) {
            let range = layout.glyphRange(for: container)
            layout.drawGlyphs(forGlyphRange: range, at: origin)
        }
    }

    private struct ImageEffect {
        let source: CGImage
        let region: CGRect
        let options: Options
        let image: CGImage
        let bounds: CGRect
    }

    let tool: Tool
    var options: Options
    // Quartz coordinates normalized to the image. In a text mark the first point is its top-left anchor.
    var points: [CGPoint]
    var text: String
    private var imageEffect: ImageEffect?

    init(tool: Tool, options: Options, points: [CGPoint], text: String = "") {
        self.tool = tool
        self.options = options
        self.points = points
        self.text = text
    }

    mutating func extend(to point: CGPoint) {
        if tool == .highlighter || points.count < 2 {
            if points.last != point { points.append(point) }
        } else {
            points[points.count - 1] = point
        }
    }

    var isDrawable: Bool {
        guard let first = points.first else { return false }
        if tool == .text { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let last = points.last, points.count > 1 else { return false }
        switch tool {
        case .rectangle, .mosaic:
            return abs(first.x - last.x) > 0.003 && abs(first.y - last.y) > 0.003
        case .arrow:
            return hypot(first.x - last.x, first.y - last.y) > 0.008
        case .highlighter: return true
        case .text: return false
        }
    }

    mutating func prepareMosaic(from original: CGImage) {
        guard tool == .mosaic, isDrawable else {
            imageEffect = nil
            return
        }
        if let imageEffect, imageEffect.source === original,
           imageEffect.region == region, imageEffect.options == options { return }

        let width = CGFloat(original.width)
        let height = CGFloat(original.height)
        let originalBounds = CGRect(x: 0, y: 0, width: width, height: height)
        let area = Self.project(region, into: originalBounds).integral.intersection(originalBounds)
        let unit = min(width, height)
        guard !area.isEmpty, !area.isNull else {
            imageEffect = nil
            return
        }

        let result: CGImage?
        if options.style == .blur {
            let radius = max(2, unit * 0.018 * options.mosaicScale)
            let blurred = CIImage(cgImage: original).clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            result = Self.blurContext.createCGImage(blurred, from: area)
        } else {
            let crop = CGRect(x: area.minX, y: height - area.maxY, width: area.width, height: area.height)
            let pixelSize = max(3, (unit * 0.035 * options.mosaicScale).rounded())
            let columns = max(1, Int((crop.width / pixelSize).rounded()))
            let rows = max(1, Int((crop.height / pixelSize).rounded()))
            if let fragment = original.cropping(to: crop),
               let thumbnail = Self.bitmap(width: columns, height: rows) {
                thumbnail.interpolationQuality = .high
                thumbnail.draw(fragment, in: CGRect(x: 0, y: 0, width: columns, height: rows))
                result = thumbnail.makeImage()
            } else {
                result = nil
            }
        }

        imageEffect = result.map {
            let bounds = CGRect(x: area.minX / width, y: area.minY / height,
                                width: area.width / width, height: area.height / height)
            return ImageEffect(source: original, region: region, options: options, image: $0, bounds: bounds)
        }
    }

    func bounds(in target: CGRect) -> CGRect {
        guard isDrawable else { return .zero }
        if tool == .text { return textGeometry(in: target)?.bounds ?? .zero }
        if tool == .mosaic { return Self.project(region, into: target) }
        guard let path = vectorPath(in: target) else { return .zero }
        let padding = options.style == .solidArrow ? 0 : lineWidth(in: target) / 2
        return path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding)
    }

    func draw(in target: CGRect, context: CGContext) {
        guard isDrawable else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: target)

        if tool == .mosaic {
            guard let imageEffect, imageEffect.region == region, imageEffect.options == options else { return }
            context.clip(to: Self.project(region, into: target))
            context.interpolationQuality = options.style == .blur ? .high : .none
            context.draw(imageEffect.image, in: Self.project(imageEffect.bounds, into: target))
            return
        }
        if tool == .text {
            drawText(in: target, context: context)
            return
        }

        guard let path = vectorPath(in: target) else { return }
        context.addPath(path)
        let ink = options.ink.color
        if options.style == .solidArrow {
            context.setFillColor(ink.cgColor)
            context.fillPath()
            return
        }
        let width = lineWidth(in: target)
        let strokeColor = options.style == .highlighter ? ink.withAlphaComponent(0.40) : ink
        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(width)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        if options.style == .dashedRectangle {
            context.setLineDash(phase: 0, lengths: [3.1 * width, 2.2 * width])
        }
        context.strokePath()
    }

    static func composite(_ original: CGImage, annotations: [PinnedAnnotation]) -> CGImage? {
        if annotations.isEmpty { return original }
        guard let context = bitmap(width: original.width, height: original.height) else { return nil }
        let target = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        context.draw(original, in: target)
        for var annotation in annotations {
            if annotation.tool == .mosaic { annotation.prepareMosaic(from: original) }
            annotation.draw(in: target, context: context)
        }
        return context.makeImage()
    }

    private func lineWidth(in target: CGRect) -> CGFloat {
        let ratio: CGFloat = options.style == .highlighter ? 0.032 : 0.0042
        let width = max(1.5, options.referenceLength * ratio * options.strokeScale)
        return width * options.targetScale(in: target)
    }

    func hitsStroke(at point: CGPoint, in target: CGRect) -> Bool {
        guard isDrawable, let path = vectorPath(in: target) else { return false }
        let isFilled = options.style == .solidArrow
        if isFilled, path.contains(point) { return true }
        let hitSlop: CGFloat = 4
        let width = 2 * hitSlop + (isFilled ? 0 : lineWidth(in: target))
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
            .contains(point)
    }

    private func vectorPath(in target: CGRect) -> CGPath? {
        guard let first = points.first, let last = points.last else { return nil }
        let start = Self.project(first, into: target)
        let end = Self.project(last, into: target)
        let rect = Self.project(region, into: target)
        let path = CGMutablePath()
        switch options.style {
        case .rectangle, .dashedRectangle:
            path.addRect(rect)
        case .roundedRectangle:
            let radius = min(min(rect.width, rect.height) * 0.125, 10 * options.targetScale(in: target))
            path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        case .ellipse:
            path.addEllipse(in: rect)
        case .solidArrow, .lineArrow:
            addArrow(to: path, from: start, to: end, in: target)
        case .line:
            path.move(to: start)
            path.addLine(to: end)
        case .highlighter, .pen:
            path.move(to: start)
            for index in 1..<(points.count - 1) {
                let previous = Self.project(points[index], into: target)
                let next = Self.project(points[index + 1], into: target)
                let midpoint = CGPoint(x: (previous.x + next.x) / 2, y: (previous.y + next.y) / 2)
                path.addQuadCurve(to: midpoint, control: previous)
            }
            path.addLine(to: end)
        case .pixelate, .blur, .plainText, .outlinedText, .labelText:
            return nil
        }
        return path
    }

    private func addArrow(to path: CGMutablePath, from start: CGPoint, to end: CGPoint, in target: CGRect) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard distance > 0 else { return }
        let width = lineWidth(in: target)
        let minimumHead = 9 * options.targetScale(in: target)
        let head = min(distance * 0.40, max(width * 4.6, minimumHead))
        let wing = head * 0.49

        func position(back: CGFloat, across: CGFloat) -> CGPoint {
            CGPoint(x: end.x - (back * dx + across * dy) / distance,
                    y: end.y - (back * dy - across * dx) / distance)
        }

        if options.style == .solidArrow {
            let neck = min(wing * 0.60, width * 0.85)
            let tail = min(wing * 0.31, width * 0.35)
            path.addLines(between: [
                end, position(back: head, across: wing), position(back: head, across: neck),
                position(back: distance, across: tail), position(back: distance, across: -tail),
                position(back: head, across: -neck), position(back: head, across: -wing)
            ])
            path.closeSubpath()
        } else {
            path.addLines(between: [start, end])
            path.addLines(between: [position(back: head, across: wing), end, position(back: head, across: -wing)])
        }
    }

    private func textGeometry(in target: CGRect) -> (bounds: CGRect, inset: CGSize, layout: TextLayout, scale: CGFloat)? {
        guard let origin = points.first else { return nil }
        let anchor = Self.project(origin, into: target)
        let scale = options.targetScale(in: target)
        guard scale > 0 else { return nil }
        // Layout once in source coordinates so TextKit rounds and wraps at the same width at every zoom.
        let source = CGRect(origin: .zero, size: options.sourceSize)
        let inset = options.textInsets(in: source)
        let available = max(1, (1 - origin.x) * source.width)
        let layout = options.textLayout(text, in: source, maximumWidth: available - inset.width * 2)
        let content = layout.size
        let width = min(available, content.width + inset.width * 2) * scale
        let height = (content.height + inset.height * 2) * scale
        return (CGRect(x: anchor.x, y: anchor.y - height, width: width, height: height),
                CGSize(width: inset.width * scale, height: inset.height * scale), layout, scale)
    }

    private func drawText(in target: CGRect, context: CGContext) {
        guard let (rect, inset, layout, scale) = textGeometry(in: target) else { return }
        if let background = options.textBackgroundColor {
            let radius = min(options.textCornerRadius(in: target), min(rect.width, rect.height) / 2)
            context.setFillColor(background.cgColor)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        let content = rect.insetBy(dx: inset.width, dy: inset.height)
        guard content.width > 0, content.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.translateBy(x: content.minX, y: content.maxY)
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layout.draw(at: .zero)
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
