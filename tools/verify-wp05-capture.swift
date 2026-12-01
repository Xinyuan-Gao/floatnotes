import CoreGraphics
import Foundation

@main
enum CaptureCheck {
    static func main() {
        let left = CaptureDisplay(id: 29, frame: CGRect(x: -1500, y: 88, width: 1500, height: 900), scale: 1)
        let right = CaptureDisplay(id: 17, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 2)
        let above = CaptureDisplay(id: 31, frame: CGRect(x: 30, y: 1000, width: 1200, height: 800), scale: 1.5)
        let screens = [right, above, left]

        check(CaptureDisplay.starting(at: .init(x: -1, y: 120), among: screens) == left,
              "start stays on negative-origin non-Retina display")
        check(CaptureDisplay.starting(at: .init(x: 0, y: 120), among: screens) == right,
              "screen seam has deterministic ownership")
        check(CaptureDisplay.starting(at: .init(x: -1, y: 60), among: screens) == nil,
              "gap between disjoint screens is not a display")
        check(CaptureDisplay.starting(at: .init(x: 80, y: 1000), among: screens) == above,
              "vertically arranged seam has deterministic ownership")

        let dragAcrossScreens = CGRect(x: -15.3, y: 200.1, width: 411.2, height: 121.8)
        let clipped = unwrap(CaptureSelection(display: left, cocoaRect: dragAcrossScreens))
        check(clipped.display.id == 29 && clipped.pixelWidth == 16 && clipped.pixelHeight == 122,
              "cross-display endpoints clip on the start screen before mapping")
        check(clipped.cocoaRect.maxX == 0 && clipped.sourceRect == CGRect(x: 1484, y: 666, width: 16, height: 122),
              "negative Cocoa origin maps to selected display's local upper-left coordinates")

        let fractional = unwrap(CaptureSelection(display: right, cocoaRect: CGRect(x: 3.25, y: 4.25, width: 8.1, height: 8.1)))
        check(fractional.pixelWidth == 17 && fractional.pixelHeight == 17,
              "Retina width and height use the outward-rounded pixel edges")
        check(fractional.sourceRect == CGRect(x: 3, y: 987.5, width: 8.5, height: 8.5),
              "fractional Retina rectangles are aligned to physical pixels")
        check(fractional.isCurrent(among: screens), "identical display geometry revalidates")
        check(!fractional.isCurrent(among: [CaptureDisplay(id: 17, frame: right.frame, scale: 1), left, above]),
              "scale changes invalidate capture instead of selecting another display")
        check(!fractional.isCurrent(among: [left, above]),
              "removed display invalidates capture instead of reassigning its rectangle")
        check(CaptureSelection(display: left, cocoaRect: .init(x: 200, y: 250, width: 5, height: 5)) == nil,
              "a section wholly outside the start screen cannot capture")
        check(CaptureSelection(display: right, cocoaRect: .init(x: 0, y: 0, width: 0.8, height: 4)) == nil,
              "degenerate selection is rejected")
        check(CaptureSelection(display: .init(id: 17, frame: right.frame, scale: .nan), cocoaRect: right.frame) == nil,
              "invalid display scale fails closed")
        check(CaptureSelection(display: right, cocoaRect: .init(x: CGFloat.infinity, y: 0, width: 8, height: 8)) == nil,
              "nonfinite geometry fails closed")

        check(CaptureSelection(display: right, cocoaRect: .init(x: 20, y: 0, width: -8, height: 8)) == nil,
              "negative-size selection fails closed")

        let black = image(pixels: [0, 0, 0, 255, 0, 0, 0, 255])
        let clear = image(pixels: [0, 0, 0, 0, 0, 0, 0, 0])
        let darkDistinct = image(pixels: [0, 0, 0, 255, 12, 1, 1, 255])
        check(CaptureFrameInspection.classify(black) == .black, "opaque black frame is reported explicitly")
        check(CaptureFrameInspection.classify(clear) == .empty, "transparent frame is reported as empty")
        check(CaptureFrameInspection.classify(darkDistinct) == .usable,
              "partially dark images with visible content remain usable")
        var dot = [UInt8](repeating: 0, count: 800 * 600 * 4)
        for alpha in stride(from: 3, to: dot.count, by: 4) { dot[alpha] = 255 }
        dot[(317 * 800 + 183) * 4] = 255
        check(CaptureFrameInspection.classify(image(pixels: dot, width: 800, height: 600)) == .usable,
              "single physical pixel survives dark thumbnail fallback")
        print("PASS WP05 capture geometry and frame classification")
    }

    static func image(pixels: [UInt8], width: Int = 2, height: Int = 1) -> CGImage {
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func check(_ condition: Bool, _ label: String) {
        guard condition else { print("FAIL \(label)"); exit(2) }
        print("PASS \(label)")
    }

    static func unwrap<T>(_ item: T?) -> T {
        guard let item else { print("FAIL selected geometry missing"); exit(2) }
        return item
    }
}
