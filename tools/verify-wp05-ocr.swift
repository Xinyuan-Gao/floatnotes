import CoreGraphics
import CoreText
import Foundation

@main
enum OCRInspectionCheck {
    @MainActor static func main() async {
        let trusted = CGRect(x: 0.125, y: 0.625, width: 0.5, height: 0.25)
        let doubtful = CGRect(x: 0.125, y: 0.125, width: 0.25, height: 0.25)
        let missing = CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.125)
        let result = ImageOCR.inspectObservations([
            .init(text: "保留", confidence: 0.91, bounds: trusted),
            .init(text: "不发送", confidence: 0.38, bounds: doubtful),
            .init(text: "", confidence: 0.98, bounds: missing)
        ])
        check(result.text == "保留", "low-confidence and empty recognition cannot enter OCR text")
        check(result.unreadableRegions == [
            CGRect(x: 0.125, y: 0.625, width: 0.25, height: 0.25),
            CGRect(x: 0.5, y: 0.625, width: 0.25, height: 0.125)
        ], "known Vision boxes convert to normalized top-left coordinates")
        check(result.hasUncertainCoverage, "unobserved areas keep an uncertainty marker")
        let noText = ImageOCR.inspectObservations([.init(text: "疑", confidence: 0.05, bounds: doubtful)])
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        check(noText.text.isEmpty && noText.unreadableRegions == [unit] && noText.hasUncertainCoverage,
              "no trustworthy text marks the whole picture")
        let none = ImageOCR.inspectObservations([])
        check(none.unreadableRegions == [unit], "no Vision detections retain the whole-image fallback")
        let complete = ImageOCR.inspectObservations([.init(text: "cover", confidence: 1, bounds: unit)])
        check(!complete.hasUncertainCoverage && complete.unreadableRegions.isEmpty,
              "a full-frame trusted observation has no additional uncovered area")
        let malformed = ImageOCR.inspectObservations([
            .init(text: "trusted", confidence: 1, bounds: trusted),
            .init(text: "invalid", confidence: 1, bounds: .init(x: 0.8, y: 0.8, width: -0.1, height: 0.5)),
            .init(text: "unknown", confidence: .nan, bounds: .init(x: -0.1, y: 0.25, width: 0.3, height: 0.25))
        ])
        check(malformed.text == "trusted" && malformed.unreadableRegions.count == 1 &&
              malformed.unreadableRegions.first?.minX == 0 && malformed.hasUncertainCoverage,
              "invalid boxes stay out of the text and partially valid boxes are clipped")
        let rendered = syntheticImage(text: "SYNTHETIC OCR 123")
        let recognized: Result<ImageOCR.Inspection, Error> = await withCheckedContinuation { continuation in
            ImageOCR.inspectRedacted(rendered) { continuation.resume(returning: $0) }
        }
        check((try? recognized.get())?.text.contains("SYNTHETIC OCR") == true,
              "native Vision inspects a synthetic raster offscreen")
        let blank: Result<ImageOCR.Inspection, Error> = await withCheckedContinuation { continuation in
            ImageOCR.inspectRedacted(syntheticImage(text: nil)) { continuation.resume(returning: $0) }
        }
        check((try? blank.get())?.unreadableRegions == [unit],
              "native blank raster returns the full-image unreadable marker")
        let legacy: Result<ImageOCR.Recognition, Error> = await withCheckedContinuation { continuation in
            ImageOCR.recognize(rendered) { continuation.resume(returning: $0) }
        }
        if case .success(.text(let value)) = legacy {
            check(value.contains("SYNTHETIC OCR"), "ordinary OCR preserves its existing recognition result")
        } else {
            check(false, "ordinary OCR preserves its existing recognition result")
        }
        print("PASS WP05 OCR regions and uncertain coverage")
    }

    static func syntheticImage(text: String?) -> CGImage {
        let width = 920
        let height = 240
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let text {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 67, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ]))
            context.textPosition = CGPoint(x: 40, y: 88)
            CTLineDraw(line, context)
        }
        return context.makeImage()!
    }

    static func check(_ condition: Bool, _ label: String) {
        guard condition else { print("FAIL \(label)"); exit(2) }
        print("PASS \(label)")
    }
}
