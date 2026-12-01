import CoreGraphics
import Foundation
import Vision

enum ImageOCR {
    enum Recognition: Sendable {
        case text(String)
        case noText
    }

    struct Inspection: Equatable, Sendable {
        let text: String
        /// Clipped, normalized rectangles in the approved image's top-left coordinate space.
        let unreadableRegions: [CGRect]
        /// Vision does not report the geometry of text it never detected.
        let hasUncertainCoverage: Bool
    }

    struct DetectedText: Sendable {
        let text: String
        let confidence: Float
        let bounds: CGRect
    }

    private struct TextRegion {
        let text: String
        let bounds: CGRect

        func sharesLine(with other: TextRegion) -> Bool {
            let overlap = min(bounds.maxY, other.bounds.maxY) - max(bounds.minY, other.bounds.minY)
            let smallerHeight = min(bounds.height, other.bounds.height)
            return overlap > smallerHeight * 0.5
        }
    }

    /// Existing callers pass ordinary closures. Only the main actor invokes them.
    private struct LegacyDelivery: @unchecked Sendable {
        let complete: (Result<Recognition, Error>) -> Void

        @MainActor func deliver(_ result: Result<Recognition, Error>) { complete(result) }
    }

    private static let queue = DispatchQueue(label: "FloatNotes.ImageOCR", qos: .userInitiated)
    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let minimumConfidence: Float = 0.5

    /// Vision reads the original screenshot on a background queue and returns to the main thread.
    static func recognize(_ original: CGImage, completion: @escaping (Result<Recognition, Error>) -> Void) {
        let delivery = LegacyDelivery(complete: completion)
        queue.async {
            let result = Result {
                let regions = try detectText(in: original).compactMap { observation -> TextRegion? in
                    let text = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return TextRegion(text: text, bounds: observation.bounds)
                }
                return regions.isEmpty ? Recognition.noText : .text(assembleText(regions))
            }
            DispatchQueue.main.async { delivery.deliver(result) }
        }
    }

    /// The caller supplies the decoded, approved rendition with crop and masks baked into its pixels.
    static func inspectRedacted(_ original: CGImage,
                                completion: @escaping @MainActor @Sendable (Result<Inspection, Error>) -> Void) {
        queue.async {
            let result = Result { inspectObservations(try detectText(in: original)) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func detectText(in original: CGImage) throws -> [DetectedText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        try VNImageRequestHandler(cgImage: original, orientation: .up).perform([request])
        return (request.results ?? []).map { observation in
            let candidate = observation.topCandidates(1).first
            return DetectedText(text: candidate?.string ?? "", confidence: candidate?.confidence ?? 0,
                                bounds: observation.boundingBox)
        }
    }

    static func inspectObservations(_ observations: [DetectedText]) -> Inspection {
        var readable: [TextRegion] = []
        var unreadable: [CGRect] = []
        var observedEntireFrame = false
        for observation in observations {
            let bounds = observation.bounds
            guard bounds.origin.x.isFinite, bounds.origin.y.isFinite,
                  bounds.size.width.isFinite, bounds.size.height.isFinite,
                  bounds.size.width > 0, bounds.size.height > 0 else { continue }
            let clipped = unit.intersection(bounds)
            guard !clipped.isEmpty else { continue }
            observedEntireFrame = observedEntireFrame || clipped == unit
            let text = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if observation.confidence.isFinite, observation.confidence >= minimumConfidence, !text.isEmpty {
                readable.append(TextRegion(text: text, bounds: clipped))
            } else {
                let topDown = CGRect(x: clipped.minX, y: 1 - clipped.maxY,
                                     width: clipped.width, height: clipped.height)
                if !unreadable.contains(topDown) { unreadable.append(topDown) }
            }
        }
        guard !readable.isEmpty else {
            return Inspection(text: "", unreadableRegions: [unit], hasUncertainCoverage: true)
        }
        return Inspection(text: assembleText(readable), unreadableRegions: unreadable,
                          hasUncertainCoverage: !observedEntireFrame)
    }

    private static func assembleText(_ regions: [TextRegion]) -> String {
        // Vision uses bottom-up coordinates. Read horizontal peers from left to right.
        var rows: [[TextRegion]] = []
        let topToBottom = regions.sorted {
            if $0.bounds.midY == $1.bounds.midY { return $0.bounds.minX < $1.bounds.minX }
            return $0.bounds.midY > $1.bounds.midY
        }
        for region in topToBottom {
            if let first = rows.last?.first, first.sharesLine(with: region) {
                rows[rows.count - 1].append(region)
            } else {
                rows.append([region])
            }
        }
        return rows.map { row in
            row.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " ")
        }.joined(separator: "\n")
    }
}
