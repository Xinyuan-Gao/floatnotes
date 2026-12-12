// swiftc Sources/FloatNotes/PaperThemes.swift <app types> is unnecessary: this generator
// is assembled from the production drawing enum by tools/generate-paper-themes.py.
import AppKit

for key in PaperThemes.keys {
    for dark in [false, true] {
        let size = CGSize(width: 1400, height: 1800)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        PaperThemes.draw(key, dark: dark, in: graphics.cgContext, size: size)
        NSGraphicsContext.restoreGraphicsState()
        let filename = key + (dark ? "-dark" : "") + ".jpg"
        try bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.88])!.write(to: URL(fileURLWithPath: "Resources/backgrounds/" + filename))
        if !dark {
            let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 210, pixelsHigh: 90, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            PaperThemes.draw(key, dark: false, in: NSGraphicsContext(bitmapImageRep: small)!.cgContext, size: CGSize(width: 210, height: 90))
            try small.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!.write(to: URL(fileURLWithPath: "Resources/background-thumbs/" + filename))
        }
    }
}
