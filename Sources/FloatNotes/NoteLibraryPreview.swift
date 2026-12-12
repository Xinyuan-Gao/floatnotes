import SwiftUI

/// A read-only view inside the library window. No editor bridge, web view,
/// remote image fetch, external navigation, or floating note is created.
struct NoteLibraryPreview: View {
    let title: String
    let markdown: String
    let directory: URL
    let revision: Int
    let close: () -> Void
    var body: some View {
        ZStack {
            Color.black.opacity(0.12).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline).lineLimit(1)
                        Text(L10n.text("只读预览")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                        .buttonStyle(.plain).help(L10n.text("关闭"))
                        .accessibilityIdentifier("LibraryPreviewClose")
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        LibraryThumbnailView(markdown: markdown, root: directory, revision: revision, side: 160)
                        LibraryPreviewText(markdown: markdown)
                    }.padding(4)
                }
                Text(L10n.text("空格关闭 · ↑↓ 切换 · 回车打开"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(18)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.2)) }
            .padding(20)
        }
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .accessibilityIdentifier("LibraryPreview")
    }
}

private struct LibraryPreviewText: View {
    let markdown: String
    private struct Line: Identifiable {
        let id: Int
        let text: String
        let heading: Bool
        let code: Bool
    }
    private var lines: [Line] {
        var code = false
        return markdown.components(separatedBy: .newlines).enumerated().compactMap { index, raw in
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { code.toggle(); return nil }
            let heading = !code && trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) != nil
            var text = heading ? trimmed.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression) : raw
            if !code {
                text = text.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
                text = text.replacingOccurrences(of: #"(?i)<img\b[^>]*>"#, with: "", options: .regularExpression)
            }
            return Line(id: index, text: text, heading: heading, code: code)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines) { line in
                if line.text.isEmpty { Color.clear.frame(height: 6) }
                else {
                    Text(line.code ? AttributedString(line.text) :
                        ((try? AttributedString(markdown: line.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line.text)))
                        .font(line.code ? .system(.body, design: .monospaced) : (line.heading ? .headline : .body))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
