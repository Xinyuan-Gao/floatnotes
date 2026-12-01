import SwiftUI

/// Read-only rendering for answers, independent of the Markdown used for clipboard and note actions.
struct AIMarkdownView: View {
    let markdown: String
    var isStreaming = false
    var fontSize: CGFloat = 13

    var body: some View {
        let blocks = AIMarkdownDocument.parse(markdown, isStreaming: isStreaming)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { block in
                row(block)
                    .padding(.top, block.id == blocks.first?.id ? 0 : block.kind.topSpacing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func row(_ block: AIMarkdownDocument.Block) -> some View {
        switch block.kind {
        case .paragraph:
            prose(block.text, font: .system(size: fontSize))
        case .heading(let level):
            let increments: [CGFloat] = [6, 4, 2, 0]
            prose(block.text, font: .system(size: fontSize + increments[level - 1], weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        case .listItem(let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                listLabel(marker)
                prose(block.text, font: .system(size: fontSize))
            }
            .padding(.leading, CGFloat(depth) * 15)
        case .quote:
            prose(block.text, font: .system(size: fontSize))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(.secondary.opacity(0.35))
                        .frame(width: 2)
                        .accessibilityHidden(true)
                }
        case .divider:
            Divider().padding(.vertical, 2).accessibilityHidden(true)
        case .code(let language):
            VStack(alignment: .leading, spacing: 3) {
                if !language.isEmpty {
                    Text(language).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                Text(block.text)
                    .font(.system(size: fontSize - 1, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func prose(_ source: String, font: Font) -> some View {
        Text(AIMarkdownDocument.inline(source))
            .font(font)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func listLabel(_ marker: AIMarkdownDocument.Marker) -> some View {
        switch marker {
        case .bullet:
            Text(verbatim: "•").accessibilityHidden(true)
                .font(.system(size: fontSize)).foregroundStyle(.secondary).frame(width: 14)
        case .number(let number):
            Text(verbatim: "\(number).")
                .font(.system(size: fontSize).monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 18, alignment: .trailing)
        case .task(let done):
            Image(systemName: done ? "checkmark.square" : "square")
                .font(.system(size: fontSize - 1))
                .foregroundStyle(done ? Color.accentColor : .secondary)
                .frame(width: 14)
                .accessibilityLabel(done ? L10n.text("已完成") : L10n.text("待完成"))
        }
    }
}

enum AIMarkdownDocument {
    enum Marker: Equatable {
        case bullet, number(String), task(Bool)
    }

    enum Kind: Equatable {
        case paragraph, heading(Int), listItem(Marker, depth: Int), quote, divider, code(String)

        var topSpacing: CGFloat {
            if case .listItem = self { return 3 }
            return 8
        }
    }

    struct Block: Identifiable, Equatable {
        let id: Int
        let kind: Kind
        let text: String
    }

    private struct Fence {
        let id: Int
        let delimiter: Character
        let count: Int
        let language: String

        func closes(with line: Substring) -> Bool {
            let marks = line.prefix(while: { $0 == delimiter })
            return marks.count >= count && line.dropFirst(marks.count).allSatisfy(Self.isHorizontalSpace)
        }

        fileprivate static func isHorizontalSpace(_ character: Character) -> Bool {
            character == " " || character == "\t"
        }
    }

    static func parse(_ source: String, isStreaming: Bool) -> [Block] {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var blocks: [Block] = []
        var prose: (id: Int, kind: Kind)?
        var proseLines: [Substring] = []
        var fence: Fence?
        var codeLines: [Substring] = []
        var orderedNumbers: [Int: Int] = [:]

        func flushProse() {
            guard let pending = prose else { return }
            blocks.append(.init(id: pending.id, kind: pending.kind, text: proseLines.joined(separator: "\n")))
            prose = nil
            proseLines.removeAll(keepingCapacity: true)
        }

        func appendProse(_ line: Substring, as kind: Kind, at id: Int) {
            if prose?.kind != kind {
                flushProse()
                prose = (id, kind)
            }
            proseLines.append(line)
        }

        for (id, line) in lines.enumerated() {
            let text = line.drop(while: Fence.isHorizontalSpace)
            let lastLine = id == lines.count - 1
            let partial = isStreaming && lastLine
            if let opened = fence {
                if !partial && opened.closes(with: text) {
                    blocks.append(.init(id: opened.id, kind: .code(opened.language), text: codeLines.joined(separator: "\n")))
                    fence = nil
                    codeLines.removeAll(keepingCapacity: true)
                } else if !lastLine || !line.isEmpty {
                    codeLines.append(line)
                }
                continue
            }
            if text.isEmpty {
                flushProse()
                continue
            }
            let divider = isDivider(text)
            if !divider, let (sourceMarker, body) = listItem(in: text) {
                flushProse()
                let indent = line[..<text.startIndex].reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                let depth = indent / 2
                orderedNumbers = orderedNumbers.filter { $0.key <= depth }
                let marker: Marker
                if case .number(let literal) = sourceMarker, let start = Int(literal) {
                    let number = orderedNumbers[depth].map { $0 + 1 } ?? start
                    orderedNumbers[depth] = number
                    marker = .number(String(number))
                } else {
                    orderedNumbers[depth] = nil
                    marker = sourceMarker
                }
                blocks.append(.init(id: id, kind: .listItem(marker, depth: min(4, depth)), text: String(body)))
                continue
            }

            orderedNumbers.removeAll(keepingCapacity: true)
            if !lastLine, let opening = openingFence(in: text, at: id) {
                flushProse()
                fence = opening
            } else if divider && !partial {
                flushProse()
                blocks.append(.init(id: id, kind: .divider, text: ""))
            } else if let (level, title) = heading(in: text, trimClosing: !partial) {
                flushProse()
                blocks.append(.init(id: id, kind: .heading(level), text: String(title)))
            } else if text.first == ">", !partial || text.count > 1 {
                let quote = text.dropFirst()
                appendProse(quote.first == " " ? quote.dropFirst() : quote, as: .quote, at: id)
            } else {
                appendProse(line, as: .paragraph, at: id)
            }
        }
        flushProse()
        if let opened = fence {
            // An unfinished fence can still display its content without interpreting inline markup.
            blocks.append(.init(id: opened.id, kind: .code(opened.language), text: codeLines.joined(separator: "\n")))
        }
        return blocks
    }

    private static func openingFence(in line: Substring, at id: Int) -> Fence? {
        guard let delimiter = line.first, delimiter == "`" || delimiter == "~" else { return nil }
        let marks = line.prefix(while: { $0 == delimiter })
        let info = line.dropFirst(marks.count)
        guard marks.count >= 3, delimiter != "`" || !info.contains("`") else { return nil }
        let language = info.split(whereSeparator: Fence.isHorizontalSpace).first.map(String.init) ?? ""
        return Fence(id: id, delimiter: delimiter, count: marks.count, language: language)
    }

    private static func isDivider(_ line: Substring) -> Bool {
        guard let marker = line.first, marker == "-" || marker == "*" else { return false }
        return line.allSatisfy { $0 == marker || Fence.isHorizontalSpace($0) }
            && line.count(where: { $0 == marker }) >= 3
    }

    private static func heading(in line: Substring, trimClosing: Bool) -> (Int, Substring)? {
        let marks = line.prefix(while: { $0 == "#" })
        guard (1...4).contains(marks.count) else { return nil }
        let title = line.dropFirst(marks.count)
        guard let separator = title.first, Fence.isHorizontalSpace(separator) else { return nil }
        let body = title.drop(while: Fence.isHorizontalSpace)
        guard !body.isEmpty else { return nil }
        if trimClosing, let closing = title.range(of: #"[ \t]+#+[ \t]*$"#, options: .regularExpression) {
            return (marks.count, title[..<closing.lowerBound].drop(while: Fence.isHorizontalSpace))
        }
        return (marks.count, body)
    }

    private static func listItem(in line: Substring) -> (Marker, Substring)? {
        guard let first = line.first else { return nil }
        let marker: Marker
        let tail: Substring
        if ["-", "*", "+"].contains(first) {
            marker = .bullet
            tail = line.dropFirst()
        } else {
            let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
            let suffix = line.dropFirst(digits.count)
            guard (1...9).contains(digits.count), suffix.first == "." else { return nil }
            marker = .number(String(digits))
            tail = suffix.dropFirst()
        }
        guard let separator = tail.first, Fence.isHorizontalSpace(separator) else { return nil }
        let body = tail.drop(while: Fence.isHorizontalSpace)
        guard !body.isEmpty else { return nil }
        let check = body.prefix(3)
        if marker == .bullet, ["[ ]", "[x]", "[X]"].contains(check) {
            let rest = body.dropFirst(check.count)
            if rest.isEmpty || rest.first.map(Fence.isHorizontalSpace) == true {
                return (.task(check != "[ ]"), rest.drop(while: Fence.isHorizontalSpace))
            }
        }
        return (marker, body)
    }

    static func inline(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                               failurePolicy: .throwError)
        guard let text = try? AttributedString(markdown: source, options: options) else {
            return AttributedString(source)
        }
        return text.transformingAttributes(\.link, \.imageURL) { link, image in
            image.value = nil
            guard let url = link.value else { return }
            let scheme = url.scheme?.lowercased()
            if (scheme != "https" && scheme != "http") || url.host?.isEmpty != false {
                link.value = nil
            }
        }
    }
}
