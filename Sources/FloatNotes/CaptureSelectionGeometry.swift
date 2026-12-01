import CoreGraphics

/// The display that owned the gesture at mouse-down. All geometry is frozen in Cocoa points.
struct CaptureDisplay: Equatable, Sendable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    static func starting(at point: CGPoint, among displays: [Self]) -> Self? {
        displays.first {
            point.x >= $0.frame.minX && point.x < $0.frame.maxX
                && point.y >= $0.frame.minY && point.y < $0.frame.maxY
        }
    }
}

struct CaptureSelection: Equatable, Sendable {
    let display: CaptureDisplay
    let cocoaRect: CGRect
    /// ScreenCaptureKit uses display-local points from the upper-left corner.
    let sourceRect: CGRect
    let pixelWidth: Int
    let pixelHeight: Int

    init?(display: CaptureDisplay, cocoaRect: CGRect) {
        let frame = display.frame
        let scale = display.scale
        guard display.id != 0, scale.isFinite && scale > 0,
              frame.isFinitePositiveCaptureRect, cocoaRect.isFinitePositiveCaptureRect else { return nil }
        let clipped = frame.intersection(cocoaRect)
        guard clipped.width >= 1, clipped.height >= 1, !clipped.isNull else { return nil }
        let maxDisplayX = (frame.width * scale).rounded(.down)
        let maxDisplayY = (frame.height * scale).rounded(.down)
        guard maxDisplayX < CGFloat(Int.max), maxDisplayY < CGFloat(Int.max) else { return nil }
        let left = max(0, ((clipped.minX - frame.minX) * scale).rounded(.down))
        let top = max(0, ((frame.maxY - clipped.maxY) * scale).rounded(.down))
        let right = min(maxDisplayX, ((clipped.maxX - frame.minX) * scale).rounded(.up))
        let bottom = min(maxDisplayY, ((frame.maxY - clipped.minY) * scale).rounded(.up))
        guard right > left, bottom > top else { return nil }
        self.display = display
        pixelWidth = Int(right - left)
        pixelHeight = Int(bottom - top)
        sourceRect = CGRect(x: left / scale, y: top / scale,
                            width: (right - left) / scale, height: (bottom - top) / scale)
        self.cocoaRect = CGRect(x: frame.minX + sourceRect.minX, y: frame.maxY - sourceRect.maxY,
                                width: sourceRect.width, height: sourceRect.height)
    }

    func isCurrent(among displays: [CaptureDisplay]) -> Bool { displays.contains(display) }
}

private extension CGRect {
    var isFinitePositiveCaptureRect: Bool {
        origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
            && size.width > 0 && size.height > 0 && maxX.isFinite && maxY.isFinite
    }
}

/// Render a thumbnail for the usual case, then inspect physical pixels by strip
/// only when the thumbnail is all dark/transparent. Thin marks survive the fallback.
enum CaptureFrameInspection: Equatable {
    case usable, empty, black

    static func classify(_ image: CGImage) -> Self {
        guard image.width > 0, image.height > 0 else { return .empty }
        if let thumbnail = scan(image, width: min(48, image.width), height: min(48, image.height)),
           thumbnail == .usable { return .usable }
        // Keep the allocation small even when the user selected an entire Retina display.
        let rowBytes = image.width.multipliedReportingOverflow(by: 4)
        guard !rowBytes.overflow, rowBytes.partialValue > 0 else { return .empty }
        let rows = max(1, 262_144 / rowBytes.partialValue)
        var opaque = false
        for y in stride(from: 0, to: image.height, by: rows) {
            let height = min(rows, image.height - y)
            guard let strip = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: height)),
                  let result = scan(strip, width: strip.width, height: strip.height) else { return .empty }
            if result == .usable { return .usable }
            opaque = opaque || result == .black
        }
        return opaque ? .black : .empty
    }

    private static func scan(_ image: CGImage, width: Int, height: Int) -> Self? {
        guard width > 0, height > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .none
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(bounds)
        context.draw(image, in: bounds)
        var visible = false
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * context.bytesPerRow + x * 4
                if pixels[offset + 3] != 0 {
                    visible = true
                    if pixels[offset] != 0 || pixels[offset + 1] != 0 || pixels[offset + 2] != 0 { return .usable }
                }
            }
        }
        return visible ? .black : .empty
    }
}
