import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IconGenerationError: LocalizedError {
    case invalidSource
    case failedRendition(Int)

    var errorDescription: String? {
        switch self {
        case .invalidSource:
            return "图标原图必须是 1024×1024 的透明 PNG。"
        case .failedRendition(let pixels):
            return "无法生成 \(pixels)×\(pixels) 的图标。"
        }
    }
}

func makeIconset(from source: URL, in output: URL) throws {
    let sourceData = try Data(contentsOf: source)
    guard let decoder = CGImageSourceCreateWithData(sourceData as CFData, nil),
          CGImageSourceGetType(decoder) as String? == UTType.png.identifier,
          let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil),
          image.width == 1024, image.height == 1024,
          [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
    else { throw IconGenerationError.invalidSource }

    let iconset = output.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

    let input = CIImage(cgImage: image)
    let context = CIContext(options: [.useSoftwareRenderer: true])
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var renditions = [1024: sourceData]

    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let filename = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            if renditions[pixels] == nil {
                let filter = CIFilter.lanczosScaleTransform()
                filter.inputImage = input
                filter.scale = Float(pixels) / Float(image.width)
                let rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
                guard let scaled = filter.outputImage,
                      let bitmap = context.createCGImage(scaled, from: rect, format: .RGBA8, colorSpace: colorSpace)
                else { throw IconGenerationError.failedRendition(pixels) }
                let data = NSMutableData()
                guard let encoder = CGImageDestinationCreateWithData(
                    data, UTType.png.identifier as CFString, 1, nil
                ) else { throw IconGenerationError.failedRendition(pixels) }
                CGImageDestinationAddImage(encoder, bitmap, nil)
                guard CGImageDestinationFinalize(encoder) else {
                    throw IconGenerationError.failedRendition(pixels)
                }
                renditions[pixels] = data as Data
            }
            try renditions[pixels]!.write(to: iconset.appendingPathComponent(filename))
        }
    }
}

guard CommandLine.arguments.count == 3 else {
    fputs("用法：swift tools/IconGenerator.swift <原图.png> <输出目录>\n", stderr)
    exit(2)
}

do {
    try makeIconset(
        from: URL(fileURLWithPath: CommandLine.arguments[1]),
        in: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    )
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
