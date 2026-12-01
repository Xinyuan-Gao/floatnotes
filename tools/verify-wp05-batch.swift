import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct MultimodalBatchCheck {
    typealias Batch = MultimodalBatch

    static func main() {
        do {
            try redactionSurvivesEncoding()
            try redactionSurvivesCropAndDownsampling()
            try cropAndMaximumRaster()
            try orderedApprovedPayloadAndLimits()
            try projectedEvidenceBounds()
            try sessionResetAndStableOCR()
            try destinationAndRequestScopes()
            print("PASS WP05 image batches")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    static func redactionSurvivesEncoding() throws {
        let width = 238
        let height = 129
        let secret = CGRect(x: 43, y: 37, width: 107, height: 67)
        let a = image(width: width, height: height) { x, y in
            secret.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                ? (UInt8((x + y) % 256), UInt8((x * y) % 256), 181) : (91, 96, 105)
        }
        let b = image(width: width, height: height) { x, y in
            secret.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) ? (9, 173, 28) : (91, 96, 105)
        }
        let marker = "WP05_PRIVATE_FILE:///Users/fixture/no-export.jpg"
        let metadata = NSMutableData()
        guard let exporter = CGImageDestinationCreateWithData(metadata, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure("source metadata writer unavailable")
        }
        let rawMetadata = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: marker],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: marker],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 37.2, kCGImagePropertyGPSLongitude: 122.3]]
        CGImageDestinationAddImage(exporter, a, rawMetadata as CFDictionary)
        try require(CGImageDestinationFinalize(exporter), "fixture exported metadata")
        try require((metadata as Data).range(of: Data(marker.utf8)) != nil, "private source path actually present")
        let tagged = CGImageSourceCreateWithData(metadata, nil)!
        var firstPhoto = Batch.Photo(source: .init(annotated: CGImageSourceCreateImageAtIndex(tagged, 0, nil)!))
        var secondPhoto = Batch.Photo(source: .init(annotated: b))
        let mask = CGRect(x: secret.minX / CGFloat(width), y: secret.minY / CGFloat(height),
                          width: secret.width / CGFloat(width), height: secret.height / CGFloat(height))
        firstPhoto.masks = [mask]
        secondPhoto.masks = [mask]
        let rasterA = try Batch.raster(for: firstPhoto, number: 2)
        let rasterB = try Batch.raster(for: secondPhoto, number: 2)
        let jpeg = rasterA.jpeg
        try require(jpeg == rasterB.jpeg, "changing only masked source pixels cannot change a byte of encoded output")
        let decoded = try unwrap(rasterA.decoded(), "redacted bytes decode")
        let center = sample(decoded, x: Int(secret.midX), y: Int(secret.midY))
        try require(center.allSatisfy { $0 == 0 }, "mask interior is solid black in decoded send bytes")
        let outside = sample(decoded, x: 8, y: 8)
        try require(outside[0] > 50 && outside[1] > 50 && outside[2] > 50, "unmasked pixels remain visible")
        try require(jpeg.range(of: Data(marker.utf8)) == nil, "metadata source path absent")
        let properties = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(jpeg as CFData, nil)!, 0, nil)
            as? [String: Any] ?? [:]
        try require(properties[kCGImagePropertyGPSDictionary as String] == nil &&
                    properties[kCGImagePropertyExifDictionary as String] == nil, "EXIF and GPS absent")
        let taggedJPEG = NSMutableData()
        let taggedEncoder = CGImageDestinationCreateWithData(taggedJPEG, UTType.jpeg.identifier as CFString, 1, nil)!
        let tags: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: marker],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 37.2, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 122.3, kCGImagePropertyGPSLongitudeRef: "W"]
        ]
        CGImageDestinationAddImage(taggedEncoder, a, tags as CFDictionary)
        try require(CGImageDestinationFinalize(taggedEncoder), "tagged JPEG encoded")
        let inputSource = CGImageSourceCreateWithData(taggedJPEG, nil)!
        let inputProperties = CGImageSourceCopyPropertiesAtIndex(inputSource, 0, nil) as? [String: Any] ?? [:]
        let exif = inputProperties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        try require(exif?[kCGImagePropertyExifUserComment as String] as? String == marker &&
                    inputProperties[kCGImagePropertyGPSDictionary as String] != nil, "actual source EXIF user comment and GPS exist")
        let cleaned = try Batch.raster(for: .init(source: .init(annotated: CGImageSourceCreateImageAtIndex(inputSource, 0, nil)!)))
        let cleanSource = CGImageSourceCreateWithData(cleaned.jpeg as CFData, nil)!
        let cleanProperties = CGImageSourceCopyPropertiesAtIndex(cleanSource, 0, nil) as? [String: Any] ?? [:]
        try require(cleanProperties[kCGImagePropertyExifDictionary as String] == nil &&
                    cleanProperties[kCGImagePropertyGPSDictionary as String] == nil &&
                    cleaned.jpeg.range(of: Data(marker.utf8)) == nil, "true tagged JPEG sheds private metadata")
        try require(SHA256.hash(data: jpeg) == SHA256.hash(data: bytes(in: rasterA.dataURL)),
                    "hash of local preview equals wire image")
        print("PASS pixel noninterference, black mask decode, original EXIF/GPS/path removal, byte-identical local/wire SHA256")
    }

    static func redactionSurvivesCropAndDownsampling() throws {
        let width = 1800
        let height = 960
        let masked = CGRect(x: 220, y: 417, width: 693, height: 345)
        let crop = CGRect(x: 60, y: 30, width: 1700, height: 900)
        func fixture(_ salt: Int) -> CGImage {
            image(width: width, height: height) { x, y in
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                let seed = masked.contains(point) || !crop.contains(point) ? salt : 0
                return (UInt8((x + seed) % 251), UInt8((y * 13 + seed) % 253), UInt8((x + y + seed * 3) % 251))
            }
        }
        func fraction(_ rect: CGRect) -> CGRect {
            .init(x: rect.minX / CGFloat(width), y: rect.minY / CGFloat(height),
                  width: rect.width / CGFloat(width), height: rect.height / CGFloat(height))
        }
        // Use source pixel boundaries safely inset from floating-point mask
        // edges so the fixture only varies pixels known to be discarded.
        let input = [fixture(7), fixture(190)]
        let result = try input.map { value in
            var photo = Batch.Photo(source: .init(annotated: value))
            photo.crop = fraction(crop)
            photo.masks = [fraction(masked)]
            return try Batch.raster(for: photo)
        }
        try require(result[0].pixelWidth == 1600 && result[0].pixelHeight == 847,
                    "large crop actually resampled")
        try require(result[0].jpeg == result[1].jpeg, "no masked or cropped raw pixel can influence resampled JPEG")
        let fractional = try [false, true].map { alternate in
            let input = image(width: 100, height: 100) { x, y in
                if alternate && (x == 10 || x == 89 || y == 10 || y == 89) { return (200, 20, 65) }
                return (80, 95, 111)
            }
            var photo = Batch.Photo(source: .init(annotated: input))
            photo.crop = .init(x: 0.1025, y: 0.1025, width: 0.795, height: 0.795)
            return try Batch.raster(for: photo)
        }
        try require(fractional[0].pixelWidth == 78 && fractional[0].jpeg == fractional[1].jpeg,
                    "fractional crop cannot retain a partially excluded source pixel")
        print("PASS mixed-scale crop, conservative pixel boundaries and pre-resampling mask protect every encoded byte")
    }

    static func cropAndMaximumRaster() throws {
        let original = image(width: 2420, height: 1210) { _, y in y < 605 ? (208, 30, 20) : (33, 42, 204) }
        let selected = image(width: 120, height: 90) { _, _ in (42, 168, 36) }
        var photo = Batch.Photo(source: .init(annotated: original, selection: selected))
        let large = try Batch.raster(for: photo)
        try require(large.pixelWidth == 1600 && large.pixelHeight == 800, "preserve aspect; cap long edge")
        photo.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let clipped = try Batch.raster(for: photo)
        try require(clipped.pixelWidth == 1210 && clipped.pixelHeight == 605, "crop before scale; do not upscale")
        try require(sample(clipped.decoded()!, x: 10, y: 10)[0] > 160, "top-left normalized crop orientation")
        photo.variant = .selection
        photo.crop = nil
        try expectsFailure("selection requires an explicit crop") { try Batch.raster(for: photo) }
        photo.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        let cut = try Batch.raster(for: photo)
        try require(cut.pixelWidth == 120 && cut.pixelHeight == 90 && sample(cut.decoded()!, x: 16, y: 20)[1] > 140,
                    "selection uses the supplied independent selected region")
        photo.crop = .init(x: 2, y: 2, width: 0.4, height: 0.4)
        try expectsFailure("invalid geometry rejected") { try Batch.raster(for: photo) }
        print("PASS 1600 px proportional bound, top-left crop, selection and fail-closed geometry")
    }

    static func orderedApprovedPayloadAndLimits() throws {
        var session = Batch.Session()
        let photos = (1...4).map { value in
            Batch.Photo(source: .init(annotated: image(width: 28 + value, height: 22) { _, _ in
                (UInt8(70 * value % 250), 165, UInt8(33 * value))
            }))
        }
        session.replacePhotos([photos[2], photos[1], photos[0], photos[3]])
        for count in 1...4 {
            var limited = Batch.Session()
            limited.replacePhotos(Array(session.photos.prefix(count)))
            let snapshot = try limited.prepare(question: "逐个说明", includeHistory: false, destination: destination())
            let request = try unwrap(JSONSerialization.jsonObject(with: snapshot.preview.body) as? [String: Any], "JSON")
            let messages = try unwrap(request["messages"] as? [[String: Any]], "messages")
            let parts = try unwrap(messages.last?["content"] as? [[String: Any]], "multi-parts")
            let wire = parts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }
            try require(wire.count == count, "actual ordered count preserved")
            for (index, value) in wire.enumerated() {
                let prepared = snapshot.images[index]
                try require(prepared.number == index + 1 && prepared.imageID == limited.photos[index].id,
                            "stable batch order and figure numbers")
                try require(SHA256.hash(data: bytes(in: value)) == SHA256.hash(data: prepared.jpeg),
                            "same encoding for each prepared figure and wire")
            }
        }
        try expectsFailure("model cap rejects four for model limit two") {
            try session.prepare(question: "保留四图", includeHistory: false, destination: destination(limit: 2))
        }
        try expectsFailure("unknown vision rejects before any image preparation") {
            try session.prepare(question: "未知模型", includeHistory: false, destination: destination(limit: 0))
        }
        let five = photos + [Batch.Photo(source: .init(annotated: photos[0].source.annotated))]
        session.replacePhotos(five)
        try expectsFailure("five exceeds hard limit") {
            try session.prepare(question: "五图", includeHistory: false, destination: destination())
        }
        session.replacePhotos(photos)
        try expectsFailure("UTF8 rather than character budget") {
            try session.prepare(question: String(repeating: "问", count: 6000), includeHistory: false, destination: destination())
        }
        print("PASS exact JSON and ordered bytes for 1–4 figures, hard/model cap, unavailable vision and 16 KiB UTF-8 gate")
    }

    static func projectedEvidenceBounds() throws {
        let source = Batch.Source(annotated: image(width: 100, height: 80) { _, _ in (80, 140, 160) },
            annotations: [
                .init(id: "IN", text: "inside", bounds: .init(x: 0.6, y: 0.4, width: 0.1, height: 0.125)),
                .init(id: "OUT", text: "outside", bounds: .init(x: 0.1, y: 0.1, width: 0.1, height: 0.1)),
                .init(id: "UNKNOWN", text: "unlocated")
            ])
        var session = Batch.Session(source: source)
        var photo = session.photos[0]
        photo.crop = .init(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
        session.replacePhotos([photo])
        photo = session.photos[0]
        photo.selectedAnnotationIDs = ["IN", "OUT", "UNKNOWN"]
        session.replacePhotos([photo])
        let snapshot = try session.prepare(question: "定位", includeHistory: false, destination: destination())
        try require(snapshot.annotationIDsByImage[source.id] == ["IN"], "crop excludes outside and unlocated annotations")
        let highlight = try unwrap(snapshot.annotationBoundsByImage[source.id]?["IN"], "mapped highlight")
        try require(abs(highlight.origin.x - 0.2) < 0.0001 && abs(highlight.origin.y - 0.3) < 0.0001 &&
                    abs(highlight.width - 0.2) < 0.0001 && abs(highlight.height - 0.25) < 0.0001,
                    "normalize visible annotation in frozen cropped JPEG coordinates")
        photo.crop = nil
        session.replacePhotos([photo])
        photo = session.photos[0]
        photo.selectedAnnotationIDs = ["UNKNOWN"]
        session.replacePhotos([photo])
        let whole = try session.prepare(question: "图号", includeHistory: false, destination: destination())
        try require(whole.annotationIDsByImage[source.id] == ["UNKNOWN"] &&
                    whole.annotationBoundsByImage[source.id]?["UNKNOWN"] == nil, "unlocated ID maps to image only")
        print("PASS selected evidence highlights projected onto exact JPEG; unlocated ID maps only to photo")
    }

    static func sessionResetAndStableOCR() throws {
        let source = Batch.Source(annotated: image(width: 80, height: 65) { _, _ in (202, 71, 11) }, annotations: [
            .init(id: "X1", text: "OLD-ANNOTATION", bounds: CGRect(x: 0.30, y: 0.32, width: 0.25, height: 0.20)),
            .init(id: "X2", text: "VALID-BUT-UNCHECKED"),
            .init(id: "X3", text: "VISIBLE-ANNOTATION", bounds: CGRect(x: 0.76, y: 0.79, width: 0.12, height: 0.1))
        ])
        var session = Batch.Session(source: source)
        var selected = session.photos[0]
        selected.selectedAnnotationIDs = ["X1", "X3"]
        let previousImage = try Batch.raster(for: selected)
        try require(selected.setOCR(.init(text: "OLD-OCR"), from: previousImage), "OCR bound to approved raster")
        selected.includesOCR = true
        session.replacePhotos([selected])
        session.replaceContext([.init(imageID: source.id, text: "OLD-CONTEXT", included: true),
                                .init(text: "UNCHECKED-MANUAL")])
        let initial = try session.prepare(question: "OLD-QUESTION", includeHistory: false, destination: destination())
        try require(String(decoding: initial.preview.body, as: UTF8.self).contains("OLD-OCR"), "checked OCR appears")
        try require(session.appendTurn(answer: "OLD-REPLY", from: initial), "admit one answer to active session")
        try require(!session.appendTurn(answer: "DOUBLE", from: initial), "one result per request")
        let followup = try session.prepare(question: "SAME-SESSION", includeHistory: true, destination: destination())
        try require(String(decoding: followup.preview.body, as: UTF8.self).contains("OLD-REPLY"), "approved history can be included")
        let oldID = session.id
        var redacted = session.photos[0]
        redacted.masks = [CGRect(x: 0.28, y: 0.25, width: 0.36, height: 0.32)]
        try require(!redacted.setOCR(.init(text: "LATE OCR"), from: previousImage), "reject OCR for prior redaction revision")
        session.replacePhotos([redacted])
        try require(session.id != oldID && session.turns.isEmpty && session.archivedTurns.map(\.answer) == ["OLD-REPLY"],
                    "reset outbound lineage while preserving local text history")
        try require(!session.isCurrent(followup) && !session.appendTurn(answer: "LATE-REPLY", from: followup),
                    "ignore stale or cancel generation")
        redacted = session.photos[0]
        redacted.selectedAnnotationIDs = ["X1", "X2", "X3"]
        session.replacePhotos([redacted])
        let fresh = try session.prepare(question: "NEW-QUESTION", includeHistory: true, destination: destination())
        let json = String(decoding: fresh.preview.body, as: UTF8.self)
        try require(!json.contains("OLD-") && !json.contains("UNCHECKED") && json.contains("VISIBLE-ANNOTATION"),
                    "cropped/masked/unknown annotation and all old derived context absent")
        try require(fresh.annotationIDsByImage[source.id] == ["X3"], "map only visible approved references")
        session.setMode(.ocrText)
        let textDestination = destination(vision: false)
        try expectsFailure("explicit OCR choice needed for every selected image") {
            try session.prepare(question: "OCR-only", includeHistory: false, destination: textDestination)
        }
        let safeRaster = try Batch.raster(for: redacted)
        try require(redacted.setOCR(.init(text: "NEW-OCR", hasUnreadableRegions: true), from: safeRaster), "fresh OCR")
        redacted.includesOCR = true
        session.replacePhotos([redacted])
        let ocr = try session.prepare(question: "OCR-only", includeHistory: false, destination: textDestination)
        let ocrJSON = String(decoding: ocr.preview.body, as: UTF8.self)
        try require(!ocrJSON.contains("base64") && !ocrJSON.contains("OLD-") && ocrJSON.contains("NEW-OCR") &&
                    ocrJSON.contains("无法识别"), "OCR text-only with explicit recognition gaps and no historical leak")
        try require(ocr.images.count == 1 && ocr.mode == .ocrText, "retain local evidence without sending image")
        session.setMode(.vision)
        let second = Batch.Photo(source: .init(annotated: source.annotated))
        session.replacePhotos([session.photos[0], second])
        var approved = session.photos[0]
        approved.includesOCR = true
        session.replacePhotos([approved, second])
        let beforeRemoval = try session.prepare(question: "BEFORE-REMOVAL", includeHistory: false, destination: destination())
        try require(String(decoding: beforeRemoval.preview.body, as: UTF8.self).contains("NEW-OCR"), "OCR in original consented batch")
        try require(session.appendTurn(answer: "REPLY-WITH-REMOVED-FIGURE", from: beforeRemoval), "before-removal answer recorded")
        session.replacePhotos([session.photos[0]])
        let afterRemoval = try session.prepare(question: "AFTER-REMOVAL", includeHistory: true, destination: destination())
        let afterRemovalBody = String(decoding: afterRemoval.preview.body, as: UTF8.self)
        try require(!afterRemovalBody.contains("NEW-OCR") && !afterRemovalBody.contains("REPLY-WITH-REMOVED-FIGURE"),
                    "order change clears old OCR selections even on a retained source")
        session.replacePhotos([second])
        try require(session.turns.isEmpty && session.context.isEmpty, "old source removed and linked history stays archived")
        print("PASS new redaction lineage, old photo/OCR/reply isolation, scoped evidence and explicit OCR-only fallback")
    }

    static func destinationAndRequestScopes() throws {
        let src = Batch.Source(annotated: image(width: 12, height: 12) { _, _ in (80, 100, 120) })
        var session = Batch.Session(source: src)
        let first = try session.prepare(question: "ENDPOINT-FIXTURE", includeHistory: false, destination: destination())
        try require(session.appendTurn(answer: "NO-CROSS-ENDPOINT", from: first), "record local endpoint answer")
        let next = try session.prepare(question: "OTHER", includeHistory: true,
                                       destination: destination(endpoint: "http://localhost:9555/chat/completions"))
        try require(next.priorTurns.isEmpty && !String(decoding: next.preview.body, as: UTF8.self).contains("NO-CROSS-ENDPOINT"),
                    "changed destination cannot acquire older reply history")
        print("PASS frozen destination and reply lineage")
    }

    static func destination(limit: Int = 4, vision: Bool = true,
                            endpoint: String = "http://127.0.0.1:8081/chat/completions") -> AIOutboundPreview.Destination {
        .init(endpoint: URL(string: endpoint)!, model: vision ? "fixture-vision" : "fixture-text",
              vision: vision, credentialRevision: 1, imageLimit: vision ? limit : 0)
    }

    static func bytes(in dataURL: String) -> Data {
        Data(base64Encoded: String(dataURL.split(separator: ",", maxSplits: 1)[1]))!
    }

    static func image(width: Int, height: Int, rgba: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width {
                    let (r, g, b) = rgba(x, y)
                    let offset = (y * width + x) * 4
                    raw[offset] = r
                    raw[offset + 1] = g
                    raw[offset + 2] = b
                    raw[offset + 3] = 255
                }
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false,
                      intent: .defaultIntent)!
    }

    static func sample(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: 3))
    }

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ text: String) { description = text } }
    static func require(_ condition: Bool, _ label: String) throws { if !condition { throw Failure(label) } }
    static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    static func expectsFailure<T>(_ message: String, _ action: () throws -> T) throws {
        do { _ = try action() } catch { return }
        throw Failure(message)
    }
}
