import AppKit
import SwiftUI
import ImageIO
import Darwin

/// ImageIO decoding and disk access stay off the UI thread. Only attachment
/// filenames accepted by the existing Markdown parser are considered.
actor LibraryThumbnailCache {
    static let shared = LibraryThumbnailCache()
    struct Result {
        let image: NSImage
        let filename: String
        let fingerprint: String
    }
    private let cache = NSCache<NSString, NSImage>()
    init() { cache.countLimit = 128; cache.totalCostLimit = 32 * 1024 * 1024 }

    func image(markdown: String, root: URL, maxPixels: Int = 96) -> Result? {
        guard !Task.isCancelled else { return nil }
        let rootFD = Darwin.open(root.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return nil }
        defer { Darwin.close(rootFD) }
        let attachmentsFD = openat(rootFD, "attachments", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard attachmentsFD >= 0 else { return nil }
        defer { Darwin.close(attachmentsFD) }
        var directoryInfo = stat()
        guard fstat(attachmentsFD, &directoryInfo) == 0 else { return nil }
        for name in DraftAttachmentReferences.orderedImageNames(in: markdown) {
            guard !Task.isCancelled else { return nil }
            let fd = openat(attachmentsFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, info.st_size > 0, info.st_size <= 64 * 1024 * 1024 else { continue }
            let key = "\(directoryInfo.st_dev):\(directoryInfo.st_ino):\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(maxPixels)"
            if let image = cache.object(forKey: key as NSString) {
                return Result(image: image, filename: name, fingerprint: key)
            }
            guard let data = try? file.readToEnd(),
                  let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, Double(width) * Double(height) <= 160_000_000,
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: min(max(maxPixels, 40), 1024),
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary), !Task.isCancelled else { continue }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            cache.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
            return Result(image: image, filename: name, fingerprint: key)
        }
        return nil
    }
}

struct LibraryThumbnailView: View {
    let markdown: String
    let root: URL
    let revision: Int
    var side: CGFloat = 38
    @State private var image: NSImage?
    @State private var loadedRequest: Request?
    private struct Request: Hashable {
        let markdown: String
        let root: URL
        let revision: Int
        let side: CGFloat
    }
    private var request: Request { Request(markdown: markdown, root: root, revision: revision, side: side) }
    var body: some View {
        let visible = loadedRequest == request ? image : nil
        Color.clear
        .frame(width: visible == nil ? 0 : side, height: visible == nil ? 0 : side)
        .overlay {
            if let image = visible {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side > 40 ? 10 : 6))
                    .accessibilityLabel(L10n.text("图片笔记"))
            }
        }
        .task(id: request) {
            let currentRequest = request
            image = nil
            loadedRequest = nil
            let result = await LibraryThumbnailCache.shared.image(markdown: markdown, root: root,
                maxPixels: Int(side * 2))
            guard !Task.isCancelled else { return }
            image = result?.image
            loadedRequest = currentRequest
        }
    }
}
