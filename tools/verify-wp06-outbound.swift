import Foundation

// Compile in isolation with the production AI client and confirmation set.
final class Settings: @unchecked Sendable {
    static let shared = Settings()
    var aiEnabled = true
    var aiBaseURL = "https://review.example/v1"
    var aiModelName = "text-test"
    var aiVisionModelName = "vision-test"
    var aiVisionImageLimit = 1
}

@main
enum OutboundConsentChecks {
    @MainActor static func main() async throws {
        let sensitive = "Selected test text and only this text."
        let messages: [AIClient.Message] = [
            .init(role: "system", text: "system"),
            .init(role: "user", text: sensitive, imageURL: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMImKYBAAJIAQ90mc1rAAAAAElFTkSuQmCC"),
            .init(role: "assistant", text: "previous local answer")
        ]
        var consent = AIOutboundConsent()
        precondition(consent.pending == nil)
        let first = try AIClient.prepare(messages: messages, vision: true)
        consent.stage(first)
        precondition(consent.pending?.destination.model == "vision-test")
        precondition(consent.pending?.destination.endpoint.path == "/v1/chat/completions")
        let encoded = try JSONSerialization.jsonObject(with: first.body) as? [String: Any]
        precondition(encoded?["model"] as? String == "vision-test")
        precondition(first.messages[1].text == sensitive)
        consent.discard()
        let cancelled = consent.approve(id: first.id, current: nil)
        precondition(cancelled == nil, "Cancelling must invalidate the old button")

        consent.stage(first)
        Settings.shared.aiModelName = "new-text"
        Settings.shared.aiVisionModelName = "different-vision"
        let mismatched = try consent.approve(id: first.id, current: AIClient.destination(vision: true))
        precondition(mismatched == nil && consent.pending == nil)
        let next = try AIClient.prepare(messages: messages, vision: true)
        consent.stage(next)
        let stale = try consent.approve(id: first.id, current: AIClient.destination(vision: true))
        precondition(stale == nil && consent.pending?.id == next.id)
        let approved = try consent.approve(id: next.id, current: AIClient.destination(vision: true))
        precondition(approved?.preview.body == next.body && consent.pending == nil)
        let repeated = try consent.approve(id: next.id, current: AIClient.destination(vision: true))
        precondition(repeated == nil)
        print("PASS frozen preview payload, cancel, stale ID, changed model, single approval")

        Settings.shared.aiBaseURL = "http://example.test/v1"
        do {
            _ = try AIClient.prepare(messages: messages, vision: true)
            fatalError("Plaintext remote endpoint unexpectedly accepted")
        } catch AIClient.ClientError.invalidURL {}
        for url in ["http://127.0.0.1:3319/v1", "http://localhost:3319/v1", "http://[::1]:3319/v1"] {
            Settings.shared.aiBaseURL = url
            let result = try AIClient.prepare(messages: messages, vision: true)
            precondition(result.destination.isLoopback)
        }
        Settings.shared.aiEnabled = false
        do {
            _ = try AIClient.prepare(messages: messages, vision: true)
            fatalError("Disabled AI unexpectedly staged request")
        } catch AIClient.ClientError.disabled {}
        print("PASS HTTPS boundary, loopback HTTP and disabled state")
        if let scratch = ProcessInfo.processInfo.environment["WP06_OUTBOUND_SCRATCH"],
           let port = ProcessInfo.processInfo.environment["WP06_OUTBOUND_PORT"], let portNumber = UInt16(port),
           portNumber > 1024 {
            try await testDelivery(scratch: URL(fileURLWithPath: scratch), port: portNumber)
        }
    }

    @MainActor private static func testDelivery(scratch: URL, port: UInt16) async throws {
        let environment = ProcessInfo.processInfo.environment
        precondition(scratch.lastPathComponent.hasPrefix("wp06-network-"))
        precondition(environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"] == scratch.appendingPathComponent("credentials.json").path)
        let requestURL = scratch.appendingPathComponent("actual.json")
        let countURL = scratch.appendingPathComponent("request-count")
        func count() -> Int { (try? String(contentsOf: countURL, encoding: .utf8)).flatMap(Int.init) ?? 0 }

        Settings.shared.aiEnabled = true
        Settings.shared.aiBaseURL = "http://127.0.0.1:\(port)/v1"
        Settings.shared.aiModelName = "synthetic-test"
        var consent = AIOutboundConsent()
        let popup = try AIClient.prepare(messages: [.init(role: "user", text: "Synthetic popup template")])
        let triage = try AITriageOutbound.prepare(selectedMarkdown: ["## Allowed selected\nOne excerpt"],
                                                   approvedTitles: ["Allowed topic"])
        let triageJSON = try JSONSerialization.jsonObject(with: Data(triage.messages[1].text.utf8)) as? [String: Any]
        precondition((triageJSON?["entries"] as? [[String: Any]])?.count == 1)
        precondition(triageJSON?["noteTitles"] as? [String] == ["Allowed topic"])
        for preview in [popup, triage] {
            consent.stage(preview)
            try await Task.sleep(for: .milliseconds(100))
            precondition(count() == 0)
            consent.discard()
            precondition(consent.approve(id: preview.id, current: preview.destination) == nil)
        }
        print("PASS popup and selected-only triage staging/cancel both produce zero network requests")

        consent.stage(triage)
        guard let approval = consent.approve(id: triage.id, current: triage.destination) else {
            fatalError("Cannot approve current review")
        }
        var deltas: [String] = []
        let value = try await AIClient.stream(approved: approval) { deltas.append($0) }
        let body = try Data(contentsOf: requestURL)
        precondition(value == "WP06 synthetic response" && deltas == [value])
        precondition(body == triage.body && count() == 1)
        do {
            _ = try await AIClient.stream(approved: approval) { _ in fatalError("Duplicate response") }
            fatalError("An already dispatched approval sent twice")
        } catch AIClient.ClientError.expiredReview {}
        precondition(count() == 1)
        print("PASS wire bytes equal reviewed bytes, one network request for one confirmation, approval replay blocked")

        consent.stage(popup)
        guard let stale = consent.approve(id: popup.id, current: popup.destination) else {
            fatalError("Cannot stage current popup")
        }
        try AIKeychain.save("new-synthetic-key")
        do {
            _ = try await AIClient.stream(approved: stale) { _ in fatalError("Expired preview response") }
            fatalError("A credential update should invalidate authorization")
        } catch AIClient.ClientError.expiredReview {}
        precondition(count() == 1)
        print("PASS saved credential change after preview blocks transport")
    }
}
