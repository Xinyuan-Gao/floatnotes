import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum WP09DropToTabCheck {
    @MainActor static func main() throws {
        let payload = try EdgeDropPayload(text: ["第一行\r\n第二行", "<img src=\"file:///Users/demo/private.png\">",
                                                 "设备 device_id='ABCD' /Users/demo/private.png", "打开 `/Users/demo/private folder/secret.png`"],
                                          links: [URL(string: "https://example.test/spec?a=1")!,
                                                  URL(string: "https://example.test/spec?a=1")!,
                                                  URL(string: "https://example.test/case?device_id=abc&view=1")!],
                                          imageData: [])
        try require(payload.text.first == "第一行\n第二行", "normalizes line endings")
        try require(payload.text.allSatisfy { !$0.contains("/Users/") && !$0.contains("ABCD") && !$0.contains("file:") && !$0.contains("secret.png") },
                    "local path and explicit device identifier never survive accepted text")
        try require(payload.links.map(\.absoluteString) == ["https://example.test/spec?a=1", "https://example.test/case?view=1"],
                    "HTTP links stay ordered and deduplicated; device identifier parameters omitted")
        let markdown = try payload.markdown(capturedAt: Date(timeIntervalSince1970: 0), attachmentNames: [])
        try require(markdown.contains("1970-01-01T00:00:00Z") && markdown.contains("<https://example.test/spec?a=1>") &&
                    !markdown.contains("<img") && !markdown.contains("/Users/"), "portable timestamp and explicit URL; text cannot inject HTML")
        try rejects("file URLs are not treated as web links") {
            _ = try EdgeDropPayload(text: [], links: [URL(fileURLWithPath: "/tmp/not-an-image.txt")], imageData: [])
        }
        try rejects("credentialed links are refused") {
            _ = try EdgeDropPayload(text: [], links: [URL(string: "https://guest:secret@example.test/")!], imageData: [])
        }
        try rejects("aggregate text budget is enforced") {
            _ = try EdgeDropPayload(text: [String(repeating: "测", count: 24_000)], links: [], imageData: [])
        }
        try rejects("oversize raw image is refused before decode") {
            _ = try EdgeDropPayload(text: [], links: [], imageData: [Data(count: 16 * 1024 * 1024 + 1)])
        }
        try rejects("bogus encoded image is refused") {
            _ = try EdgeDropPayload(text: [], links: [], imageData: [Data("not an image".utf8)])
        }

        let source = try fixtureJPEG()
        let images = try EdgeDropPayload(text: [], links: [], imageData: [source, source])
        try require(images.images.map { max($0.image.width, $0.image.height) } == [1_600, 1_600] &&
                    images.images.allSatisfy { $0.image.height > $0.image.width }, "images are transformed to correct orientation and capped at 1600 px")
        try require(images.images[0].bytes == images.images[1].bytes && images.images[0].bytes != source, "raster output deterministic for identical input")
        let canonical = CGImageSourceCreateWithData(images.images[0].bytes as CFData, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(canonical, 0, nil) as? [String: Any] ?? [:]
        try require(properties[kCGImagePropertyGPSDictionary as String] == nil && !images.images[0].bytes.contains(Data("PRIVATE FIXTURE".utf8)),
                    "encoded pixels discard GPS, description, and source metadata")
        let portable = try images.markdown(capturedAt: Date(timeIntervalSince1970: 0), attachmentNames: ["drop-a.jpg", "drop-a.jpg"])
        try require(portable.components(separatedBy: "attachments/drop-a.jpg").count == 2, "valid relative path is deduplicated")
        try rejects("traversing attachment path rejected") {
            _ = try images.markdown(capturedAt: Date(), attachmentNames: ["../outside.png"])
        }
        try rejects("a fifth image is refused") {
            _ = try EdgeDropPayload(text: [], links: [], imageData: Array(repeating: source, count: 5))
        }

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("wp09-drop-check-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let file = temporary.appendingPathComponent("safe.jpg")
        try source.write(to: file)
        let alias = temporary.appendingPathComponent("alias.jpg")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        try require(EdgeDropPayload.readImageFile(file) == source, "regular local image bytes load within bound")
        try rejects("symlink input rejected") { _ = try EdgeDropPayload.readImageFile(alias) }
        try rejects("directory input rejected") { _ = try EdgeDropPayload.readImageFile(temporary) }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let linkItem = NSPasteboardItem()
        linkItem.setString("ignored alternate title", forType: .string)
        linkItem.setString("https://example.test/selected", forType: .URL)
        let fileItem = NSPasteboardItem()
        fileItem.setString(file.absoluteString, forType: .fileURL)
        let selection = NSPasteboardItem()
        selection.setString("retained selection", forType: .string)
        try require(pasteboard.writeObjects([linkItem, fileItem, selection]), "write independently named fixture pasteboard")
        try require(EdgeDropPayload.accepts(pasteboard), "AppKit types qualify without loading image bytes")
        let frozen = try EdgeDropPayload.capture(from: pasteboard)
        pasteboard.clearContents()
        let resumed = try frozen.decode()
        try require(resumed.text == ["retained selection"] && resumed.links.map(\.absoluteString) == ["https://example.test/selected"] &&
                    resumed.images.count == 1, "copied pasteboard accepts mixed selection, file and URL without re-reading or alt duplication")

        print("PASS WP09 drop parser, budgets, metadata redaction, portable Markdown and file scope (\(checks) assertions)")
    }

    @MainActor private static var checks = 0
    private struct Failure: Error { let description: String }

    @MainActor private static func require(_ result: @autoclosure () throws -> Bool, _ description: String) throws {
        guard try result() else { throw Failure(description: description) }
        checks += 1
    }

    @MainActor private static func rejects(_ description: String, attempt: () throws -> Void) throws {
        do { try attempt() }
        catch is EdgeDropPayload.Failure { checks += 1; return }
        throw Failure(description: description)
    }

    private static func fixtureJPEG() throws -> Data {
        let context = CGContext(data: nil, width: 1_800, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.5, green: 0.3, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1_800, height: 200))
        let data = NSMutableData()
        let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(output, context.makeImage()!, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: "PRIVATE FIXTURE"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw Failure(description: "could not create image fixture") }
        return data as Data
    }
}
