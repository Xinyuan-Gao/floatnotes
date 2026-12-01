import AppKit
import ImageIO
import UniformTypeIdentifiers

enum AIClient {
    static let configurationDidChange = Notification.Name("FloatNotesAIConfigurationDidChange")
    private final class ConfigurationClock: @unchecked Sendable {
        let lock = NSLock()
        var revision: UInt64 = 0
    }

    private static let configurationClock = ConfigurationClock()
    private static var configurationRevision: UInt64 {
        configurationClock.lock.withLock { configurationClock.revision }
    }

    static func didChangeConfiguration() {
        configurationClock.lock.withLock { configurationClock.revision &+= 1 }
        NotificationCenter.default.post(name: configurationDidChange, object: nil)
    }

    enum RequestLimits {
        case multimodal

        static let maxImages = 4
        static let maxTextBytes = 16 * 1024
        static let maxBodyBytes = 12 * 1024 * 1024
        static let maxImageEdge = 1_600
    }

    enum ApprovedTransport: Equatable, Sendable {
        case standard, exactEndpoint
    }

    struct Message: Encodable, Sendable {
        let role: String
        let text: String
        let imageURLs: [String]

        init(role: String, text: String, imageURL: String? = nil) {
            self.init(role: role, text: text, imageURLs: imageURL.map { [$0] } ?? [])
        }

        init(role: String, text: String, imageURLs: [String]) {
            self.role = role
            self.text = text
            self.imageURLs = imageURLs
        }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: Field.self)
            try fields.encode(role, forKey: .role)
            if imageURLs.isEmpty {
                try fields.encode(text, forKey: .content)
            } else {
                let textPart = Part(type: "text", text: text, imageURL: nil)
                let imageParts = imageURLs.map { Part(type: "image_url", text: nil, imageURL: ImageURL(url: $0)) }
                try fields.encode([textPart] + imageParts, forKey: .content)
            }
        }

        private enum Field: String, CodingKey { case role, content }
        private struct ImageURL: Encodable { let url: String }
        private struct Part: Encodable {
            let type: String
            let text: String?
            let imageURL: ImageURL?
            enum CodingKeys: String, CodingKey { case type, text; case imageURL = "image_url" }
        }
    }

    enum ClientError: LocalizedError {
        case disabled, missingURL, invalidURL, missingModel, credential, badResponse, emptyResponse
        case badJSON, imageEncoding, server(Int), timeout, unreachable, rejected, expiredReview, incompleteStream
        case visionUnsupported, invalidImagePayload
        case imageLimitExceeded(actual: Int, limit: Int)
        case textLimitExceeded(bytes: Int)
        case requestLimitExceeded(bytes: Int)

        var needsSettings: Bool {
            switch self {
            case .disabled, .missingURL, .invalidURL, .missingModel, .credential, .visionUnsupported,
                 .server(401), .server(403), .server(404):
                return true
            default:
                return false
            }
        }

        var errorDescription: String? {
            switch self {
            case .disabled: return L10n.text("请先在设置中开启 AI 功能。")
            case .missingURL: return L10n.text("请在 AI 助手设置中填写接口地址。")
            case .invalidURL: return L10n.text("请填写有效的 HTTPS 接口地址。本机回环服务可使用 HTTP。")
            case .missingModel: return L10n.text("请在 AI 助手设置中填写模型名称。")
            case .credential: return L10n.text("无法读取 API Key，请检查钥匙串访问权限。")
            case .badResponse: return L10n.text("服务返回了无法识别的响应，请核对接口地址。")
            case .emptyResponse: return L10n.text("模型没有返回文字，请重试或更换模型。")
            case .badJSON: return L10n.text("模型没有返回可读取的整理结果，请重试。")
            case .imageEncoding: return L10n.text("无法准备要发送的图片。")
            case .server(400): return L10n.text("服务拒绝请求（400），请检查模型是否支持本次输入。")
            case .server(401): return L10n.text("API Key 无效或未填写（401）。")
            case .server(403): return L10n.text("当前凭据没有接口或模型访问权限（403）。")
            case .server(404): return L10n.text("未找到模型或接口（404），请核对模型名称和地址。")
            case .server(429): return L10n.text("服务请求过多或额度不足（429），请稍后重试。")
            case .server(let status): return L10n.text("AI 服务请求失败（\(status)），请稍后重试。")
            case .timeout: return L10n.text("连接 AI 服务超时，请检查网络后重试。")
            case .unreachable: return L10n.text("无法连接 AI 服务，请检查接口地址、网络或本机服务。")
            case .rejected: return L10n.text("AI 服务未能完成请求，请检查模型配置后重试。")
            case .expiredReview: return L10n.text("接口、模型能力或凭据已更新，请重新预览并确认发送。")
            case .incompleteStream: return L10n.text("未完成 · 流式回答未正常结束。重试可能重复计费。")
            case .visionUnsupported: return L10n.text("当前模型的图片能力未启用。请切换识图模型，或选择本地 OCR 文本。")
            case .invalidImagePayload: return L10n.text("图片编码无法预览。请重新添加或裁剪后重试。")
            case .imageLimitExceeded(let actual, let limit):
                return L10n.text("已选 \(actual) 张，当前最多 \(limit) 张。请移除多余图片。")
            case .textLimitExceeded(let bytes):
                return L10n.text("提问、指令与历史合计 \(bytes) 字节，超过 16 KiB。请缩短文字或去掉历史。")
            case .requestLimitExceeded(let bytes):
                return L10n.text("完整请求为 \(bytes) 字节，超过 12 MiB。请移除或裁剪图片，再查看预览。")
            }
        }
    }

    private struct Envelope: Decodable {
        struct Choice: Decodable {
            let index: Int?
            let delta: Content?
            let message: Content?
            let finishReason: String?

            private enum CodingKeys: String, CodingKey {
                case index, delta, message
                case finishReason = "finish_reason"
            }
        }

        struct Content: Decodable {
            struct Part: Decodable { let text: String? }
            let text: String?

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Field.self)
                text = (try? fields.decode(String.self, forKey: .content))
                    ?? (try? fields.decode([Part].self, forKey: .content)).map { $0.compactMap(\.text).joined() }
            }

            private enum Field: String, CodingKey { case content }
        }

        let choices: [Choice]?
        let error: ServiceError?
        struct ServiceError: Decodable {
            // 响应错误文案可能包含凭据或请求内容，只判断服务端是否报告错误。
            init(from decoder: Decoder) throws {}
        }
        var firstChoice: Choice? {
            choices?.first(where: { $0.index == 0 }) ?? choices?.first(where: { $0.index == nil })
        }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        private let allowsSameOriginPOST: Bool

        init(allowsSameOriginPOST: Bool) { self.allowsSameOriginPOST = allowsSameOriginPOST }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            // 凭据只交给配置的来源，正文也不跟随跨站跳转。
            let original = task.originalRequest?.url.flatMap(AIClient.credentialOrigin)
            let redirected = request.url.flatMap(AIClient.credentialOrigin)
            completionHandler(allowsSameOriginPOST && original != nil && original == redirected && request.httpMethod == "POST"
                              ? request : nil)
        }
    }

    private static let session = makeSession(allowsSameOriginPOST: true)
    private static let exactEndpointSession = makeSession(allowsSameOriginPOST: false)

    private static func makeSession(allowsSameOriginPOST: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 240
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: RedirectPolicy(allowsSameOriginPOST: allowsSameOriginPOST), delegateQueue: nil)
    }

    static func credentialOrigin(for value: String) -> String? {
        guard let url = try? endpoint(from: value) else { return nil }
        return credentialOrigin(url)
    }

    private static func credentialOrigin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.lowercased() else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        if let port = url.port, port != (scheme == "https" ? 443 : 80) { origin.port = port }
        return origin.string
    }

    private static func endpoint(from base: String) throws -> URL {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { throw ClientError.missingURL }
        guard var components = URLComponents(string: base), let scheme = components.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else {
            throw ClientError.invalidURL
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        components.percentEncodedPath = path
        guard let url = components.url, credentialOrigin(url) != nil,
              scheme == "https" || AIOutboundPreview.Destination.isLoopback(host) else { throw ClientError.invalidURL }
        return url
    }

    static func destination(vision: Bool) throws -> AIOutboundPreview.Destination {
        let revision = configurationRevision
        let settings = Settings.shared
        guard settings.aiEnabled else { throw ClientError.disabled }
        let url = try endpoint(from: settings.aiBaseURL)
        let defaultModel = settings.aiModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let visionModel = settings.aiVisionModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = vision && !visionModel.isEmpty ? visionModel : defaultModel
        guard !model.isEmpty else { throw ClientError.missingModel }
        let destination = AIOutboundPreview.Destination(endpoint: url, model: model, vision: vision,
            credentialRevision: AIKeychain.revision, imageLimit: vision ? settings.aiVisionImageLimit : 0,
            configurationRevision: revision)
        guard revision == configurationRevision else { throw ClientError.expiredReview }
        return destination
    }

    static func prepare(messages: [Message], vision: Bool = false, stream: Bool = true,
                        maxTokens: Int? = nil, limits: RequestLimits? = nil) throws -> AIOutboundPreview {
        try AIOutboundPreview(destination: destination(vision: vision), messages: messages,
                              stream: stream, maxTokens: maxTokens, limits: limits)
    }

    static func isCurrent(_ preview: AIOutboundPreview) -> Bool {
        (try? destination(vision: preview.destination.vision)) == preview.destination
    }

    private static func request(for preview: AIOutboundPreview, transport: ApprovedTransport = .standard) throws -> URLRequest {
        guard isCurrent(preview) else { throw ClientError.expiredReview }
        let endpoint = preview.destination.endpoint
        guard let key = try? AIKeychain.load(legacyOrigin: credentialOrigin(endpoint),
                                             migrateLegacyCredential: transport == .standard) else {
            throw ClientError.credential
        }
        guard isCurrent(preview) else { throw ClientError.expiredReview }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(preview.stream ? "text/event-stream, application/json" : "application/json",
                         forHTTPHeaderField: "Accept")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = preview.body
        return request
    }

    static func testConnection() async throws -> Int {
        try Task.checkCancellation()
        let start = ContinuousClock.now
        let probe = try prepare(messages: [.init(role: "user", text: "Reply with OK.")], stream: false, maxTokens: 16)
        var request = try request(for: probe)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await session.data(for: request)
            try validate(response)
            let envelope = try decodeEnvelope(data)
            guard envelope.firstChoice != nil else { throw ClientError.badResponse }
            let elapsed = start.duration(to: .now).components
            return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
        } catch { throw friendly(error) }
    }

    static func stream(approved: AIOutboundPreview.Approved, transport: ApprovedTransport = .standard,
                       onDelta: @escaping @Sendable @MainActor (String) -> Void) async throws -> String {
        try Task.checkCancellation()
        guard let preview = approved.consume() else { throw ClientError.expiredReview }
        let request = try request(for: preview, transport: transport)
        try Task.checkCancellation()
        let transportSession = transport == .exactEndpoint ? exactEndpointSession : session
        do {
            let (bytes, response) = try await transportSession.bytes(for: request)
            return try await withTaskCancellationHandler {
                defer { bytes.task.cancel() }
                try validate(response)
                try Task.checkCancellation()
                if response.mimeType?.lowercased() == "text/event-stream" {
                    return try await readEvents(bytes, onDelta: onDelta)
                }

                var data = Data()
                for try await byte in bytes { data.append(byte) }
                try Task.checkCancellation()
                let envelope = try decodeEnvelope(data)
                let choice = envelope.firstChoice
                let text = choice?.message?.text ?? choice?.delta?.text ?? ""
                if !text.isEmpty { await deliver(text, onDelta: onDelta) }
                if let choice { _ = try isTerminal(choice) }
                try Task.checkCancellation()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ClientError.emptyResponse
                }
                return text
            } onCancel: { bytes.task.cancel() }
        } catch { throw friendly(error) }
    }

    private static func readEvents(_ bytes: URLSession.AsyncBytes,
                                   onDelta: @escaping @Sendable @MainActor (String) -> Void) async throws -> String {
        var output = ""
        var line = Data()
        var event = [String]()
        var lastWasCR = false

        func consumeEvent() async throws -> Bool {
            guard !event.isEmpty else { return false }
            let value = event.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            event.removeAll(keepingCapacity: true)
            guard !value.isEmpty else { return false }
            if value == "[DONE]" { return true }
            let envelope = try decodeEnvelope(Data(value.utf8))
            guard let choice = envelope.firstChoice else { return false }
            if let text = choice.delta?.text ?? choice.message?.text, !text.isEmpty {
                try Task.checkCancellation()
                output += text
                await deliver(text, onDelta: onDelta)
            }
            return try isTerminal(choice)
        }

        func consumeLine() async throws -> Bool {
            defer { line.removeAll(keepingCapacity: true) }
            if line.isEmpty { return try await consumeEvent() }
            guard let text = String(data: line, encoding: .utf8) else { throw ClientError.badResponse }
            if text == "data" {
                event.append("")
            } else if text.hasPrefix("data:") {
                let value = text.dropFirst(5)
                event.append(String(value.first == " " ? value.dropFirst() : value))
            }
            return false
        }

        var done = false
        do {
            for try await byte in bytes {
                if byte == 13 || (byte == 10 && !lastWasCR) { done = try await consumeLine() }
                else if byte != 10 { line.append(byte) }
                lastWasCR = byte == 13
                if done { break }
            }
        } catch {
            let failure = friendly(error)
            if failure is CancellationError { throw failure }
            if error is URLError || !output.isEmpty { throw ClientError.incompleteStream }
            throw failure
        }
        // SSE dispatches an event only at a blank line. A dangling data line
        // is neither safe output nor evidence that the server finished.
        guard done else { throw ClientError.incompleteStream }
        try Task.checkCancellation()
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ClientError.emptyResponse
        }
        return output
    }

    private static func isTerminal(_ choice: Envelope.Choice) throws -> Bool {
        switch choice.finishReason {
        case nil, "": return false
        case "stop": return true
        default: throw ClientError.incompleteStream
        }
    }

    private static func deliver(_ text: String,
                                onDelta: @escaping @Sendable @MainActor (String) -> Void) async {
        await MainActor.run {
            if !Task.isCancelled { onDelta(text) }
        }
    }

    private static func decodeEnvelope(_ data: Data) throws -> Envelope {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw ClientError.badResponse
        }
        guard envelope.error == nil else { throw ClientError.rejected }
        guard envelope.choices != nil else { throw ClientError.badResponse }
        return envelope
    }

    private static func validate(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else { throw ClientError.badResponse }
        guard (200..<300).contains(response.statusCode) else { throw ClientError.server(response.statusCode) }
    }

    private static func friendly(_ error: Error) -> Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if let error = error as? ClientError { return error }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return CancellationError()
            case .timedOut: return ClientError.timeout
            default: return ClientError.unreachable
            }
        }
        return ClientError.badResponse
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from response: String) throws -> T {
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(type, from: Data(response.utf8)) { return value }

        let sections = response.components(separatedBy: "```")
        for index in stride(from: 1, to: sections.count - 1, by: 2) {
            var payload = sections[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = payload.firstIndex(where: \.isNewline),
               payload[..<end].trimmingCharacters(in: .whitespaces).lowercased() == "json" {
                payload = String(payload[payload.index(after: end)...])
            }
            if let value = try? decoder.decode(type, from: Data(payload.utf8)) { return value }
        }

        // 未使用围栏时，按括号配对从附带说明中提取候选 JSON。
        var start: String.Index?
        var closers: [Character] = []
        var quoted = false
        var escaped = false
        for index in response.indices {
            let character = response[index]
            if quoted {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { quoted = false }
                continue
            }
            switch character {
            case "\"" where start != nil:
                quoted = true
            case "{", "[":
                if closers.isEmpty { start = index }
                closers.append(character == "{" ? "}" : "]")
            case "}", "]":
                guard closers.popLast() == character else {
                    start = nil
                    closers.removeAll(keepingCapacity: true)
                    continue
                }
                if closers.isEmpty, let candidate = start {
                    if let value = try? decoder.decode(type, from: Data(response[candidate...index].utf8)) {
                        return value
                    }
                    start = nil
                }
            default:
                break
            }
        }
        throw ClientError.badJSON
    }

    static func imageDataURL(_ image: CGImage) async throws -> String {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let jpeg = try encodeJPEG(image)
            try Task.checkCancellation()
            return "data:image/jpeg;base64," + jpeg.base64EncodedString()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    @MainActor static func imageDataURL(_ image: NSImage) async throws -> String {
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ClientError.imageEncoding
        }
        return try await imageDataURL(pixels)
    }

    private static func encodeJPEG(_ image: CGImage) throws -> Data {
        let scale = min(1, CGFloat(RequestLimits.maxImageEdge) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded(.down)))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded(.down)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ClientError.imageEncoding
        }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(target)
        context.interpolationQuality = .high
        context.draw(image, in: target)
        let encoded = NSMutableData()
        guard let pixels = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ClientError.imageEncoding }
        CGImageDestinationAddImage(destination, pixels, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ClientError.imageEncoding }
        return encoded as Data
    }
}
