import Foundation

// The companion process must supply a temporary credential store and a loopback endpoint.
final class Settings: @unchecked Sendable {
    static let shared = Settings()
    var aiEnabled = true
    var aiBaseURL = ""
    var aiModelName = "synthetic-text"
    var aiVisionModelName = "synthetic-images"
    var aiVisionImageLimit = 4
}

@main
enum WP05TransportCheck {
    private static let pics = [
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMImKYBAAJIAQ90mc1rAAAAAElFTkSuQmCC",
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOomKYBAALAATdXGb0hAAAAAElFTkSuQmCC",
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNYME0DAAM4AV+0Kn0DAAAAAElFTkSuQmCC",
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGM4MU0DAAOwAYdDzeznAAAAAElFTkSuQmCC"
    ]
    private static let png = pics[0]

    @MainActor static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["WP05_TRANSPORT_ROOT"], let port = environment["WP05_TRANSPORT_PORT"],
              UInt16(port) != nil else { preconditionFailure("The isolated server must supply all environment variables.") }
        let root = URL(fileURLWithPath: path)
        precondition(root.lastPathComponent.hasPrefix("wp05-transport-") &&
                     environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"] == root.appendingPathComponent("credentials.json").path)
        Settings.shared.aiBaseURL = "http://127.0.0.1:\(port)/v1"
        let countPath = root.appendingPathComponent("count.txt")
        func count() -> Int { (try? String(contentsOf: countPath, encoding: .utf8)).flatMap(Int.init) ?? 0 }
        var consent = AIOutboundConsent()
        let unconfirmed = try AIClient.prepare(messages: [.init(role: "user", text: "OPEN_ONLY")], limits: .multimodal)
        consent.stage(unconfirmed)
        try await Task.sleep(for: .milliseconds(75))
        precondition(count() == 0)
        consent.discard()
        precondition(consent.approve(id: unconfirmed.id, current: unconfirmed.destination) == nil)

        do {
            _ = try make("FIVE", images: [pics[0], pics[0], pics[0], pics[0], pics[0]])
            preconditionFailure("Fifth image passed")
        } catch AIClient.ClientError.imageLimitExceeded(let actual, let limit) {
            precondition(actual == 5 && limit == 4)
        }
        Settings.shared.aiVisionImageLimit = 2
        do {
            _ = try make("MODEL_CAP", images: Array(pics.prefix(3)))
            preconditionFailure("Model cap passed")
        } catch AIClient.ClientError.imageLimitExceeded(let actual, let limit) {
            precondition(actual == 3 && limit == 2)
        }
        Settings.shared.aiVisionImageLimit = 0
        do {
            _ = try make("NO_VISION", images: [png])
            preconditionFailure("Unknown/non-visual model accepted image")
        } catch AIClient.ClientError.visionUnsupported {}
        Settings.shared.aiVisionImageLimit = 4
        do {
            _ = try AIClient.prepare(messages: [.init(role: "user", text: "wrong-route", imageURLs: [png])])
            preconditionFailure("Text destination accepted image")
        } catch AIClient.ClientError.visionUnsupported {}
        do {
            _ = try make("REMOTE_IMAGE", images: ["https://example.invalid/opaque.png"])
            preconditionFailure("Remote image reference accepted")
        } catch AIClient.ClientError.invalidImagePayload {}
        do {
            _ = try make("TEXT", images: [], history: String(repeating: "文", count: 5_500))
            preconditionFailure("UTF-8 budget fell back to character count")
        } catch AIClient.ClientError.textLimitExceeded(let bytes) {
            precondition(bytes > 16 * 1024)
        }
        do {
            let tooMuch = String(repeating: "A", count: 3 * 1024 * 1024)
            _ = try make("OVER_JSON", images: Array(repeating: "data:image/jpeg;base64," + tooMuch, count: 4))
            preconditionFailure("Encoded JSON cap ignored base64 framing")
        } catch AIClient.ClientError.requestLimitExceeded(let bytes) {
            precondition(bytes > 12 * 1024 * 1024)
        }
        precondition(count() == 0)
        print("PASS zero unconfirmed requests, model and hard image caps, local encoded image-only, UTF-8 budget, whole JSON budget")

        for number in 1...4 {
            let label = "ORDER_\(number)"
            let selected = Array(pics.prefix(number).reversed())
            let outbound = try make(label, images: selected)
            try outbound.body.write(to: root.appendingPathComponent("approved-\(label).json"))
            let content = try contentParts(outbound)
            precondition(content.compactMap { ($0["image_url"] as? [String: String])?["url"] } == selected)
            var observed = [String]()
            let value = try await AIClient.stream(approved: approve(outbound)) { observed.append($0) }
            precondition(value == "received \(label)" && observed == [value])
            precondition(tryCheckedBody(root, label, outbound.body))
        }
        precondition(count() == 4)
        print("PASS 1–4 ordered image requests are exactly the approved JSON bytes")

        for (label, expected) in [("DONE_CRLF", "split"), ("FINISH_STOP", "complete"), ("JSON_FALLBACK", "json")] {
            var observed = [String]()
            let value = try await AIClient.stream(approved: approve(make(label, images: []))) { observed.append($0) }
            precondition(value == expected && observed.joined() == expected)
        }
        print("PASS [DONE], CRLF/comment framing, explicit choice stop and completed JSON")

        for (label, expected) in [
            ("TRUNCATED", "kept"), ("NO_BLANK_TERMINAL", "kept"), ("TRUNCATED_EVENT", "kept"),
            ("HTTP_LENGTH_TRUNCATED", "kept"), ("LENGTH_FINISH", "partial"),
            ("FILTERED_FINISH", "partial"), ("CHOICE_ONE_STOP", "kept"),
            ("INVALID_UTF8", "kept"), ("JSON_LENGTH", "partial")
        ] {
            var observed = [String]()
            do {
                _ = try await AIClient.stream(approved: approve(make(label, images: []))) { observed.append($0) }
                preconditionFailure("Truncated or non-successful response incorrectly succeeded: \(label)")
            } catch AIClient.ClientError.incompleteStream {
                precondition(observed.joined() == expected, "Unexpected partial deltas for \(label): \(observed)")
            }
        }
        print("PASS incomplete streams preserve only dispatched deltas; EOF, invalid terminal boundaries and non-success finish reasons fail closed")

        var observed = [String]()
        let cancelled = try approve(make("CANCEL", images: []))
        let task = Task { @MainActor in
            try await AIClient.stream(approved: cancelled) { observed.append($0) }
        }
        for _ in 0..<100 {
            if !observed.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(observed == ["first"])
        task.cancel()
        do { _ = try await task.value; preconditionFailure("Cancelled stream succeeded") }
        catch is CancellationError {}
        try await Task.sleep(for: .milliseconds(380))
        precondition(observed == ["first"])
        print("PASS cancellation stays distinct and discards late deltas")

        let written = count()
        let reverted = try approve(make("EXPIRED_REVERTED_MODEL", images: [png]))
        let originalModel = Settings.shared.aiVisionModelName
        Settings.shared.aiVisionModelName = "temporary-model"
        AIClient.didChangeConfiguration()
        Settings.shared.aiVisionModelName = originalModel
        AIClient.didChangeConfiguration()
        do {
            _ = try await AIClient.stream(approved: reverted) { _ in preconditionFailure("stale") }
            preconditionFailure("Configuration change and revert incorrectly reused approval")
        } catch AIClient.ClientError.expiredReview {}
        let capped = try make("EXPIRED_CAP", images: [png])
        let old = try approve(capped)
        Settings.shared.aiVisionImageLimit = 1
        do {
            _ = try await AIClient.stream(approved: old) { _ in preconditionFailure("stale") }
            preconditionFailure("Changed capability had an existing approval")
        } catch AIClient.ClientError.expiredReview {}
        let credential = try approve(make("EXPIRED_CREDENTIAL", images: [png]))
        try AIKeychain.save("isolated-new-key")
        do {
            _ = try await AIClient.stream(approved: credential) { _ in preconditionFailure("stale") }
            preconditionFailure("Changed credential had an existing approval")
        } catch AIClient.ClientError.expiredReview {}
        precondition(count() == written)
        print("PASS capability, credential and changed-then-reverted model invalidate prior approval without dispatch")
    }

    private static func make(_ label: String, images: [String], history: String = "") throws -> AIOutboundPreview {
        var messages: [AIClient.Message] = [.init(role: "user", text: label, imageURLs: images)]
        if !history.isEmpty { messages.append(.init(role: "assistant", text: history)) }
        return try AIClient.prepare(messages: messages, vision: !images.isEmpty, limits: .multimodal)
    }

    private static func approve(_ preview: AIOutboundPreview) throws -> AIOutboundPreview.Approved {
        var consent = AIOutboundConsent()
        consent.stage(preview)
        guard let approved = consent.approve(id: preview.id, current: try AIClient.destination(vision: preview.destination.vision)) else {
            preconditionFailure("Fresh approval was not created")
        }
        return approved
    }

    private static func tryCheckedBody(_ root: URL, _ label: String, _ expected: Data) -> Bool {
        (try? Data(contentsOf: root.appendingPathComponent("wire-\(label).json"))) == expected
    }

    private static func contentParts(_ preview: AIOutboundPreview) throws -> [[String: Any]] {
        guard let container = try JSONSerialization.jsonObject(with: preview.body) as? [String: Any],
              let messages = container["messages"] as? [[String: Any]],
              let parts = messages[0]["content"] as? [[String: Any]] else { preconditionFailure("Unexpected request shape") }
        return parts
    }
}
