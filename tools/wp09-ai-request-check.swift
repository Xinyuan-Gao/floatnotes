import CoreGraphics
import Foundation

@main
enum WP09AIRequestCheck {
    static func main() throws {
        let endpoint = URL(string: "http://127.0.0.1:8021/v1/chat/completions")!
        let vision = AIOutboundPreview.Destination(endpoint: endpoint, model: "fixture", vision: true,
                                                    credentialRevision: 0, imageLimit: 4)
        let textOnly = AIOutboundPreview.Destination(endpoint: endpoint, model: "fixture", vision: false,
                                                       credentialRevision: 0)
        let config = EdgeAIActionConfig(preset: .summarize, customPrompt: nil)
        let context = CGContext(data: nil, width: 1632, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1632, height: 32))
        var photo = MultimodalBatch.Photo(source: .init(annotated: context.makeImage()!))
        photo.masks = [CGRect(x: 0, y: 0, width: 0.5, height: 1)]
        let link = URL(string: "https://example.com/fixture")!
        let prepared = try EdgeDropAIRequest.prepare(text: ["drop fixture"], links: [link], photos: [photo],
                                                      config: config, destination: vision)
        precondition(prepared.stream && prepared.destination == vision)
        precondition(prepared.messages.count == 2 && prepared.messages[0].role == "system")
        precondition(prepared.messages[1].text.contains("drop fixture") && prepared.messages[1].text.contains(link.absoluteString))
        let image = try MultimodalBatch.raster(for: photo)
        precondition(image.pixelWidth == 1600 && prepared.messages[1].imageURLs == [image.dataURL])
        precondition(AIOutboundPreview.imageData(prepared.messages[1].imageURLs[0]) == image.jpeg)
        let object = try JSONSerialization.jsonObject(with: prepared.body) as! [String: Any]
        let messages = object["messages"] as! [[String: Any]]
        let parts = messages[1]["content"] as! [[String: Any]]
        precondition((parts[1]["image_url"] as? [String: String])?["url"] == image.dataURL)

        var consent = AIOutboundConsent()
        consent.stage(prepared)
        let approved = consent.approve(id: prepared.id, current: vision)
        precondition(approved?.consume()?.body == prepared.body && approved?.consume() == nil)
        consent.stage(prepared)
        consent.discard()
        precondition(consent.approve(id: prepared.id, current: vision) == nil)
        let updated = AIOutboundPreview.Destination(endpoint: endpoint, model: "different", vision: true,
                                                     credentialRevision: 0, imageLimit: 4)
        consent.stage(prepared)
        precondition(consent.approve(id: prepared.id, current: updated) == nil)
        precondition(consent.approve(id: prepared.id, current: vision) == nil)

        do {
            _ = try EdgeDropAIRequest.prepare(text: [], links: [], photos: [photo], config: config, destination: textOnly)
            preconditionFailure("image request must not downgrade to text")
        } catch AIClient.ClientError.visionUnsupported {}
        do {
            _ = try EdgeDropAIRequest.prepare(text: [], links: [], photos: Array(repeating: photo, count: 5),
                                              config: config, destination: vision)
            preconditionFailure("five images must exceed the provider-independent limit")
        } catch AIClient.ClientError.imageLimitExceeded(actual: 5, limit: 4) {}
        do {
            _ = try EdgeDropAIRequest.prepare(text: [String(repeating: "a", count: 16_384)], links: [], photos: [],
                                              config: config, destination: textOnly)
            preconditionFailure("prompt plus text must remain within 16 KiB")
        } catch AIClient.ClientError.textLimitExceeded {}
        print("PASS WP09 exact reviewed redacted bytes, no text downgrade, image/text budgets, stale and one-use consent")
    }
}
