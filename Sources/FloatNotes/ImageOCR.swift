import CoreGraphics
import Foundation
import Vision

enum ImageOCR {
    enum Recognition {
        case text(String)
        case noText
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

    private static let queue = DispatchQueue(label: "FloatNotes.ImageOCR", qos: .userInitiated)

    /// Vision reads the original screenshot on a background queue and returns to the main thread.
    static func recognize(_ original: CGImage, completion: @escaping (Result<Recognition, Error>) -> Void) {
        queue.async {
            let result = Result { try recognizeText(in: original) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func recognizeText(in original: CGImage) throws -> Recognition {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        try VNImageRequestHandler(cgImage: original, orientation: .up).perform([request])

        let regions = (request.results ?? []).compactMap { observation -> TextRegion? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TextRegion(text: text, bounds: observation.boundingBox)
        }
        guard !regions.isEmpty else { return .noText }

        // Vision uses bottom-up coordinates. Group separate spans on the same
        // horizontal line, then read each line from left to right.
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
        let text = rows.map { row in
            row.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " ")
        }.joined(separator: "\n")
        return .text(text)
    }
}
