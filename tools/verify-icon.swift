import AppKit
import CoreGraphics
import ImageIO

struct IconValidationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func decode(_ url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw IconValidationError(message: "无法读取 \(url.path)") }
    return image
}

struct Raster {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(_ image: CGImage) throws {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer in
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: colorSpace, bitmapInfo: format)
            else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { throw IconValidationError(message: "无法检查图标的 Alpha 通道") }
        self.width = width
        self.height = height
        pixels = bytes
    }

    func alpha(atX x: Int, y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }

    var corners: [UInt8] {
        [alpha(atX: 0, y: 0), alpha(atX: width - 1, y: 0),
         alpha(atX: 0, y: height - 1), alpha(atX: width - 1, y: height - 1)]
    }

    func margins() -> [Int] {
        var left = width, right = -1, bottom = height, top = -1
        for y in 0..<height {
            for x in 0..<width where alpha(atX: x, y: y) >= 128 {
                left = min(left, x)
                right = max(right, x)
                bottom = min(bottom, y)
                top = max(top, y)
            }
        }
        return [left, width - 1 - right, bottom, height - 1 - top]
    }
}

func unpack(_ icon: URL, into iconset: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "iconset", icon.path, "-o", iconset.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw IconValidationError(message: "iconutil 无法解包 \(icon.path)")
    }
}

func verify(_ iconset: URL, source: URL) throws -> [Int: NSImage] {
    let original = try Raster(decode(source))
    guard original.width == 1024, original.height == 1024,
          original.corners.allSatisfy({ $0 == 0 })
    else { throw IconValidationError(message: "真源 PNG 必须是透明四角的 1024×1024 图像") }

    let originalMargins = original.margins()
    var rendered: [Int: NSImage] = [:]
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            let file = iconset.appendingPathComponent(name)
            let image = try decode(file)
            let raster = try Raster(image)
            let margins = raster.margins()
            let tolerance = max(1, Int((Double(pixels) * 0.01).rounded(.up)))
            let sameMargins = zip(margins, originalMargins).allSatisfy { actual, reference in
                abs(actual - Int((Double(reference * pixels) / 1024).rounded())) <= tolerance
            }
            guard raster.width == pixels, raster.height == pixels,
                  raster.corners.allSatisfy({ $0 == 0 }), sameMargins,
                  raster.alpha(atX: pixels / 2, y: pixels / 2) >= 224
            else {
                throw IconValidationError(
                    message: "\(name) 尺寸、透明度或边距不符（\(raster.width)×\(raster.height)，四角 Alpha \(raster.corners)，边距 \(margins)）"
                )
            }
            if pixels == 1024, raster.pixels != original.pixels {
                throw IconValidationError(message: "ICNS 中的 1024 图像与真源 PNG 像素不一致")
            }
            rendered[pixels] = NSImage(cgImage: image, size: NSSize(width: pixels, height: pixels))
            print("✓ \(name) · \(pixels)×\(pixels) · 四角 Alpha \(raster.corners) · 边距 \(margins)")
        }
    }
    print("✓ 全部 10 个标准尺寸通过，1024 图像与真源 PNG 像素一致")
    return rendered
}

func savePreview(_ images: [Int: NSImage], to url: URL) throws {
    let columnWidth: CGFloat = 440
    let height: CGFloat = 590
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(columnWidth * 2), pixelsHigh: Int(height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { throw IconValidationError(message: "无法创建预览画布") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high

    for dark in [false, true] {
        let x: CGFloat = dark ? columnWidth : 0
        let background = dark
            ? NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1)
        let foreground = dark
            ? NSColor(srgbRed: 0.83, green: 0.85, blue: 0.88, alpha: 1)
            : NSColor(srgbRed: 0.29, green: 0.32, blue: 0.37, alpha: 1)

        func label(_ value: String, centeredAt point: NSPoint, font: NSFont) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: foreground]
            let text = NSAttributedString(string: value, attributes: attributes)
            text.draw(at: NSPoint(x: point.x - text.size().width / 2, y: point.y))
        }

        background.setFill()
        NSRect(x: x, y: 0, width: columnWidth, height: height).fill()
        label(dark ? "深色背景" : "浅色背景",
              centeredAt: NSPoint(x: x + columnWidth / 2, y: 553), font: .systemFont(ofSize: 16, weight: .semibold))
        images[1024]?.draw(in: NSRect(x: x + 60, y: 219, width: 320, height: 320))
        images[128]?.draw(in: NSRect(x: x + 71, y: 49, width: 128, height: 128))
        images[32]?.draw(in: NSRect(x: x + 299, y: 97, width: 32, height: 32))
        let caption = NSFont.systemFont(ofSize: 13, weight: .medium)
        label("1024 px · 缩放预览", centeredAt: NSPoint(x: x + 220, y: 196), font: caption)
        label("128 px", centeredAt: NSPoint(x: x + 135, y: 25), font: caption)
        label("32 px", centeredAt: NSPoint(x: x + 315, y: 25), font: caption)
    }
    NSGraphicsContext.restoreGraphicsState()

    guard let png = bitmap.representation(using: .png, properties: [:])
    else { throw IconValidationError(message: "无法生成预览图") }
    try png.write(to: url, options: .atomic)
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let args = Array(CommandLine.arguments.dropFirst())
guard args.count <= 3 else {
    fputs("用法：swift tools/verify-icon.swift [AppIcon.icns] [icon-preview.png] [AppIcon-source.png]\n", stderr)
    exit(2)
}
let icon = args.first.map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("Resources/AppIcon.icns")
let preview = args.count > 1 ? URL(fileURLWithPath: args[1]) : URL(fileURLWithPath: "icon-preview.png")
let source = args.count > 2 ? URL(fileURLWithPath: args[2]) : root.appendingPathComponent("Resources/AppIcon-source.png")

do {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let iconset = scratch.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try unpack(icon, into: iconset)
    try savePreview(verify(iconset, source: source), to: preview)
    print("✓ 已输出 \(preview.path)")
    print("PASS ✅")
} catch {
    fputs("FAIL ❌ \(error.localizedDescription)\n", stderr)
    exit(1)
}
