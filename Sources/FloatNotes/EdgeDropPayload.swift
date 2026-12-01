import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A frozen drag payload. Files become bounded, metadata-free pixels; paths and
/// pasteboard representations never enter a journal or an AI request.
struct EdgeDropPayload: Sendable {
    struct Image: Sendable {
        let bytes: Data
        let image: CGImage
    }

    struct Capture: Sendable {
        fileprivate enum Picture: Sendable { case file(URL), encoded(Data) }
        fileprivate let text: [String]
        fileprivate let links: [URL]
        fileprivate let pictures: [Picture]

        func decode() throws -> EdgeDropPayload {
            var images: [Data] = []
            var total = 0
            for picture in pictures {
                let bytes: Data
                switch picture {
                case .file(let url): bytes = try EdgeDropPayload.readImageFile(url)
                case .encoded(let data): bytes = data
                }
                total += bytes.count
                guard total <= EdgeDropPayload.maxAggregateImageBytes else { throw Failure.imageTooLarge }
                images.append(bytes)
            }
            return try .init(text: text, links: links, imageData: images)
        }
    }

    enum Failure: LocalizedError, Equatable {
        case empty, tooManyItems, textTooLong, invalidLink, tooManyImages, invalidImage, imageTooLarge, unreadableFile

        var errorDescription: String? {
            switch self {
            case .empty: return L10n.text("没有可投放的文字、网页链接或图片。")
            case .tooManyItems: return L10n.text("投放项目过多，请分批投放。")
            case .textTooLong: return L10n.text("文字超过投放上限，请分批投放。")
            case .invalidLink: return L10n.text("仅支持无需账号密码的 HTTP 或 HTTPS 网页链接。")
            case .tooManyImages: return L10n.text("每次最多可投放 4 张图片。")
            case .invalidImage: return L10n.text("只支持可读取的单帧 JPEG、PNG、TIFF、HEIC 或 WebP 图片。")
            case .imageTooLarge: return L10n.text("图片超过投放的体积或像素上限，请缩小后重试。")
            case .unreadableFile: return L10n.text("无法读取拖入文件。请直接拖入本机图片文件。")
            }
        }
    }

    let text: [String]
    let links: [URL]
    let images: [Image]

    static let maxImages = 4
    static let maxLongEdge = 1_600
    private static let maxItems = 32
    private static let maxLinks = 16
    private static let maxLinkBytes = 2_048
    private static let maxTextBytes = 64 * 1_024
    private static let maxImageBytes = 16 * 1_024 * 1_024
    private static let maxAggregateImageBytes = 32 * 1_024 * 1_024
    private static let maxSourceDimension = 16_384
    private static let maxSourcePixels = 40_000_000
    private static let supportedImageFormats = Set([.jpeg, .png, .tiff, .heic, .webP].map { (type: UTType) in type.identifier })

    @MainActor static let pasteboardTypes: [NSPasteboard.PasteboardType] = [.string, .URL, .fileURL, .png, .tiff]

    @MainActor static func accepts(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: pasteboardTypes) != nil
    }

    @MainActor static func read(from pasteboard: NSPasteboard) throws -> Self {
        try capture(from: pasteboard).decode()
    }

    /// Copy representations during the drag callback. Decoding and reading local
    /// files can then run on a worker without consulting the drag pasteboard again.
    @MainActor static func capture(from pasteboard: NSPasteboard) throws -> Capture {
        let items = pasteboard.pasteboardItems ?? []
        guard items.count <= maxItems else { throw Failure.tooManyItems }
        var text: [String] = []
        var links: [URL] = []
        var pictures: [Capture.Picture] = []
        var textBytes = 0
        var inlineImageBytes = 0
        for item in items {
            // A drag item often writes several representations of the same object.
            if item.types.contains(.fileURL) {
                guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL else {
                    throw Failure.unreadableFile
                }
                pictures.append(.file(url))
            } else if let type = item.availableType(from: [.png, .tiff]) {
                guard let data = item.data(forType: type), !data.isEmpty else { throw Failure.invalidImage }
                guard data.count <= maxImageBytes else { throw Failure.imageTooLarge }
                inlineImageBytes += data.count
                guard inlineImageBytes <= maxAggregateImageBytes else { throw Failure.imageTooLarge }
                pictures.append(.encoded(data))
            } else if item.types.contains(.URL) {
                guard let raw = item.string(forType: .URL), let url = URL(string: raw), raw.utf8.count <= maxLinkBytes else {
                    throw Failure.invalidLink
                }
                links.append(url)
            } else if let value = item.string(forType: .string) {
                textBytes += value.utf8.count
                guard textBytes <= maxTextBytes else { throw Failure.textTooLong }
                let line = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: line), (url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http"),
                   !line.contains(where: \.isWhitespace) {
                    links.append(url)
                } else {
                    text.append(value)
                }
            }
            guard pictures.count <= maxImages else { throw Failure.tooManyImages }
        }
        guard !text.isEmpty || !links.isEmpty || !pictures.isEmpty else { throw Failure.empty }
        return .init(text: text, links: links, pictures: pictures)
    }

    init(text: [String], links: [URL], imageData: [Data]) throws {
        guard text.count + links.count + imageData.count <= Self.maxItems, links.count <= Self.maxLinks else {
            throw Failure.tooManyItems
        }
        guard imageData.count <= Self.maxImages else { throw Failure.tooManyImages }
        guard text.reduce(0, { $0 + $1.utf8.count }) <= Self.maxTextBytes else { throw Failure.textTooLong }
        guard imageData.allSatisfy({ $0.count <= Self.maxImageBytes }),
              imageData.reduce(0, { $0 + $1.count }) <= Self.maxAggregateImageBytes else { throw Failure.imageTooLarge }

        self.text = text.map(Self.sanitizedText).filter { !$0.isEmpty }
        var seen: Set<String> = []
        self.links = try links.map(Self.safeURL).filter { seen.insert($0.absoluteString).inserted }
        images = try imageData.map(Self.raster)
        guard !self.text.isEmpty || !self.links.isEmpty || !images.isEmpty else { throw Failure.empty }
    }

    static func readImageFile(_ url: URL) throws -> Data {
        guard url.isFileURL, url.host == nil || url.host?.isEmpty == true || url.host == "localhost" else {
            throw Failure.unreadableFile
        }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { throw Failure.unreadableFile }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size > 0 else {
            throw Failure.unreadableFile
        }
        guard metadata.st_size <= maxImageBytes else { throw Failure.imageTooLarge }

        var data = Data()
        do {
            while let bytes = try handle.read(upToCount: maxImageBytes - data.count + 1), !bytes.isEmpty {
                data.append(bytes)
                guard data.count <= maxImageBytes else { throw Failure.imageTooLarge }
            }
        } catch let failure as Failure { throw failure }
        catch { throw Failure.unreadableFile }
        guard !data.isEmpty else { throw Failure.unreadableFile }
        return data
    }

    private static func raster(_ bytes: Data) throws -> Image {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source), supportedImageFormats.contains(type as String),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw Failure.invalidImage }
        guard width <= maxSourceDimension, height <= maxSourceDimension, width * height <= maxSourcePixels else {
            throw Failure.imageTooLarge
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let surface = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.invalidImage }
        let bounds = CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height)
        surface.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        surface.fill(bounds)
        surface.draw(thumbnail, in: bounds)

        let encoded = NSMutableData()
        guard let raster = surface.makeImage(),
              let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.invalidImage }
        CGImageDestinationAddImage(destination, raster, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let stripped = CGImageSourceCreateWithData(encoded as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(stripped, 0, nil) else { throw Failure.invalidImage }
        return .init(bytes: encoded as Data, image: image)
    }

    private static let sensitiveQueryParameters: Set<String> = [
        "deviceid", "deviceidentifier", "machineid", "hardwareid", "macaddress", "serialnumber",
        "imei", "idfa", "idfv", "udid", "deviceuuid", "advertisingid"
    ]

    private static func safeURL(_ url: URL) throws -> URL {
        guard url.absoluteString.utf8.count <= maxLinkBytes, var value = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["https", "http"].contains(value.scheme?.lowercased() ?? ""), let host = value.host, !host.isEmpty,
              value.user == nil, value.password == nil, !url.absoluteString.lowercased().contains("file:") else {
            throw Failure.invalidLink
        }
        if let query = value.queryItems {
            let safe = query.filter { item in
                let name = item.name.lowercased().filter(\.isLetter)
                return !sensitiveQueryParameters.contains(name) &&
                    (item.value.map { sanitizedText($0) == $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? true)
            }
            if safe.count != query.count { value.queryItems = safe.isEmpty ? nil : safe }
        }
        if let fragment = value.fragment, sanitizedText(fragment) != fragment.trimmingCharacters(in: .whitespacesAndNewlines) {
            value.fragment = nil
        }
        guard let safe = value.url, safe.absoluteString.rangeOfCharacter(from: CharacterSet(charactersIn: "<>\r\n")) == nil else {
            throw Failure.invalidLink
        }
        return safe
    }

    static func sanitizedText(_ input: String) -> String {
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let cleaned = String(normalized.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) })
        let quotedPath = #"(?ix) (["'`]) (?: file: | [A-Z]:[\\/] | ~[\\/] | \\\\ | /(?!/) | %2f ) [^\r\n<>"'`]+ \1"#
        let path = #"(?ix) (?<![\w:/]) (?: file:(?://)?[^\s<>"'`]+ | (?:[A-Z]:[\\/]|~[\\/]|\\\\|/(?!/)|%2f)[^\s<>"'`]+ )"#
        let device = #"(?ix) \b (?: device[\s_-]*(?:id(?:entifier)?|uuid) | machine[\s_-]*id | hardware[\s_-]*id | serial[\s_-]*number | imei | idfa | idfv | udid | mac[\s_-]*address ) \s*[:=]\s* (?: "[^"\r\n]+" | '[^'\r\n]+' | [^\s,;<>"'`]+ ) | \b (?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b"#
        let pathPlaceholder = L10n.text("〈已移除本机路径〉")
        return cleaned.replacingOccurrences(of: quotedPath, with: pathPlaceholder, options: .regularExpression)
            .replacingOccurrences(of: path, with: pathPlaceholder, options: .regularExpression)
            .replacingOccurrences(of: device, with: L10n.text("〈已移除设备标识〉"), options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func markdown(capturedAt: Date, attachmentNames: [String]) throws -> String {
        var sections = ["## " + L10n.text("边签投放")]
        sections += text.map { block in block.components(separatedBy: "\n").map { "> " + Self.literalMarkdown($0) }.joined(separator: "\n") }
        var seen: Set<String> = []
        for name in attachmentNames where seen.insert(name).inserted {
            guard let link = DraftHandoff.attachmentLink(name) else { throw Failure.invalidImage }
            let label = L10n.text("投放图片")
            sections.append("![\(label)](\(link))")
        }
        let date = ISO8601DateFormatter().string(from: capturedAt)
        var source = ["- " + L10n.text("采集时间（UTC）") + " · " + date]
        if !links.isEmpty {
            source += links.map { "- " + L10n.text("来源链接") + " · <\($0.absoluteString)>" }
        }
        sections.append(source.joined(separator: "\n"))
        return sections.joined(separator: "\n\n") + "\n"
    }

    private static func literalMarkdown(_ value: String) -> String {
        let escaped: Set<Character> = ["\\", "`", "*", "_", "[", "]", "#", "!", "|", "~"]
        return value.reduce(into: "") { result, character in
            if escaped.contains(character) { result.append("\\") }
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            default: result.append(character)
            }
        }
    }
}
