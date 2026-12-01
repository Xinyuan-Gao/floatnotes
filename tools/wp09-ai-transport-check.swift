import Foundation

struct Settings: Sendable {
    static let shared = Settings()
    let aiEnabled = true
    let aiBaseURL = ProcessInfo.processInfo.environment["WP09_TRANSPORT_URL"] ?? ""
    let aiModelName = "wp09-transport-fixture"
    let aiVisionModelName = ""
    let aiVisionImageLimit = 4
}

@main
enum WP09AITransportCheck {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["WP09_TRANSPORT_ROOT"],
              let keychain = environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"],
              let origin = AIClient.credentialOrigin(for: Settings.shared.aiBaseURL), origin.hasPrefix("http://127.0.0.1:"),
              URL(fileURLWithPath: directory).lastPathComponent.hasPrefix("wp09-ai-wire-") else {
            preconditionFailure("The verifier requires an isolated credential store and loopback URL")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        precondition(URL(fileURLWithPath: keychain).standardizedFileURL.path == root.appendingPathComponent("credentials.json").path)
        let preview = try AIClient.prepare(messages: [.init(role: "user", text: "WP09 strict transport fixture")])
        try preview.body.write(to: root.appendingPathComponent("approved.json"))
        var consent = AIOutboundConsent()
        consent.stage(preview)
        guard let grant = consent.approve(id: preview.id, current: preview.destination) else { preconditionFailure() }
        do {
            #if WP09_BASELINE
            let result = try await AIClient.stream(approved: grant) { _ in }
            #else
            let result = try await AIClient.stream(approved: grant, transport: .exactEndpoint) { _ in }
            #endif
            precondition(result == "approved fixture response")
            print("approved response received")
        } catch AIClient.ClientError.server(307) {
            print("same-origin redirect refused")
        }
    }
}
