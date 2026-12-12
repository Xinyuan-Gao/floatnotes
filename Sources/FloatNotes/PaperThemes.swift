import AppKit
import SwiftUI

/// Original, deterministic vector stationery. No external artwork or network assets.
enum PaperThemes {
    static let keys = ["19-wheat-paper", "20-mist-mountains", "21-sage-leaves"]
    static func isAdaptive(_ key: String) -> Bool { keys.contains(key) }

    static func color(_ key: String, dark: Bool) -> NSColor {
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch key {
        case keys[0]: rgb = dark ? (0.165, 0.154, 0.135) : (0.975, 0.958, 0.917)
        case keys[1]: rgb = dark ? (0.125, 0.163, 0.190) : (0.925, 0.954, 0.971)
        case keys[2]: rgb = dark ? (0.140, 0.175, 0.151) : (0.940, 0.960, 0.925)
        default: return .controlBackgroundColor
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    static func draw(_ key: String, dark: Bool, in context: CGContext, size: CGSize, subtle: Bool = false) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(color(key, dark: dark).cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        guard isAdaptive(key) else { return }
        context.scaleBy(x: size.width / 1000, y: size.height / 1000)
        // Fine paper grain, generated from a fixed sequence and kept below text contrast.
        var seed: UInt64 = 127
        for _ in 0..<6500 {
            seed = seed &* 6364136223846793005 &+ 1
            let x = CGFloat((seed >> 32) % 10000) / 10
            seed = seed &* 6364136223846793005 &+ 1
            let y = CGFloat((seed >> 32) % 10000) / 10
            context.setFillColor(NSColor(white: dark ? 1 : 0.2, alpha: dark ? 0.018 : 0.025).cgColor)
            context.fill(CGRect(x: x, y: y, width: 0.6, height: 0.6))
        }
        let alpha: CGFloat = subtle ? 0.42 : 0.72
        let ink: NSColor
        switch key {
        case keys[0]: ink = NSColor(srgbRed: 0.64, green: 0.51, blue: 0.29, alpha: alpha)
        case keys[1]: ink = NSColor(srgbRed: 0.43, green: 0.61, blue: 0.68, alpha: alpha)
        default: ink = NSColor(srgbRed: 0.45, green: 0.59, blue: 0.43, alpha: alpha)
        }
        context.setStrokeColor(ink.withAlphaComponent(alpha * (dark ? 0.48 : 0.40)).cgColor)
        context.setFillColor(ink.withAlphaComponent(alpha * (dark ? 0.22 : 0.18)).cgColor)
        context.setLineWidth(1.2)
        context.setLineCap(.round)
        if key == keys[0] {
            for (x, y, angle) in [(850.0, 24.0, -0.19), (922, 22, 0.15), (979, 43, 0.31)] {
                context.saveGState()
                context.translateBy(x: x, y: y)
                context.rotate(by: angle)
                context.move(to: .zero)
                context.addQuadCurve(to: CGPoint(x: 0, y: 204), control: CGPoint(x: -10, y: 110))
                context.strokePath()
                for i in 0..<8 {
                    let y = CGFloat(73 + i * 15)
                    for side: CGFloat in [-1, 1] {
                        context.move(to: CGPoint(x: 0, y: y))
                        context.addQuadCurve(to: CGPoint(x: side * 19, y: y + 28), control: CGPoint(x: side * 30, y: y + 10))
                        context.addQuadCurve(to: CGPoint(x: 0, y: y), control: CGPoint(x: side * 2, y: y + 27))
                        context.drawPath(using: .fillStroke)
                    }
                }
                context.restoreGState()
            }
        } else if key == keys[1] {
            // Layered ridges remain in the bottom margin; the writing area stays clear.
            for (height, opacity) in [(140.0, 0.15), (85.0, 0.19), (38.0, 0.25)] {
                context.setFillColor(ink.withAlphaComponent(alpha * opacity).cgColor)
                context.move(to: CGPoint(x: 0, y: 0))
                context.addLine(to: CGPoint(x: 0, y: height * 0.45))
                context.addCurve(to: CGPoint(x: 500, y: height * 0.7), control1: CGPoint(x: 180, y: height * 1.9), control2: CGPoint(x: 250, y: -height * 0.5))
                context.addCurve(to: CGPoint(x: 1000, y: height * 0.5), control1: CGPoint(x: 700, y: height * 2), control2: CGPoint(x: 840, y: height * 0.1))
                context.addLine(to: CGPoint(x: 1000, y: 0))
                context.closePath()
                context.fillPath()
            }
            context.setFillColor(ink.withAlphaComponent(alpha * 0.10).cgColor)
            context.fillEllipse(in: CGRect(x: 880, y: 866, width: 52, height: 52))
        } else {
            for (x, y, angle) in [(913.0, -25.0, -0.35), (1016, 95, 0.55)] {
                context.saveGState()
                context.translateBy(x: x, y: y)
                context.rotate(by: angle)
                context.move(to: .zero)
                context.addQuadCurve(to: CGPoint(x: 0, y: 230), control: CGPoint(x: -24, y: 130))
                context.strokePath()
                for i in 0..<5 {
                    let y = CGFloat(45 + i * 33)
                    for side: CGFloat in [-1, 1] {
                        context.move(to: CGPoint(x: -5, y: y))
                        context.addCurve(to: CGPoint(x: side * 35, y: y + 33), control1: CGPoint(x: side * 38, y: y - 3), control2: CGPoint(x: side * 43, y: y + 20))
                        context.addQuadCurve(to: CGPoint(x: -5, y: y), control: CGPoint(x: side * 3, y: y + 37))
                        context.drawPath(using: .fillStroke)
                    }
                }
                context.restoreGState()
            }
        }
    }
}

struct LibraryPaperSurface: View {
    let key: String
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
            if PaperThemes.isAdaptive(key) {
                Canvas { context, size in
                    context.withCGContext { cg in
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                        PaperThemes.draw(key, dark: colorScheme == .dark, in: cg, size: size, subtle: true)
                    }
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct LibraryAppearancePicker: View {
    @Binding var selection: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("目录外观")).font(.headline)
            Text(L10n.text("只改变目录，不影响笔记纸张"))
                .font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(["none"] + PaperThemes.keys, id: \.self) { key in
                    Button { selection = key } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            LibraryPaperSurface(key: key)
                                .frame(height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay(alignment: .topTrailing) {
                                    if selection == key {
                                        Image(systemName: "checkmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.accentColor).padding(6)
                                    }
                                }
                                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(selection == key ? Color.accentColor : .secondary.opacity(0.18), lineWidth: selection == key ? 1.5 : 1) }
                            Text(key == "none" ? L10n.text("默认") : BackgroundCatalog.label(for: key))
                                .font(.caption).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(key == "none" ? L10n.text("默认") : BackgroundCatalog.label(for: key))
                    .accessibilityIdentifier("LibraryBackground.\(key)")
                    .accessibilityAddTraits(selection == key ? .isSelected : [])
                }
            }
            Divider()
            Button(L10n.text("恢复默认")) { selection = "none" }
                .buttonStyle(.link)
                .accessibilityIdentifier("LibraryBackgroundReset")
        }
        .padding(18)
        .frame(width: 286)
        .background(Color(nsColor: .windowBackgroundColor))
        .foregroundStyle(.primary)
    }
}
