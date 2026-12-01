import Foundation

struct TodoProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
}

enum MarkdownTodoCounter {
    static func count(in markdown: String) -> TodoProgress? {
        var completed = 0
        var total = 0
        var containers = [Container]()
        var fence: Fence?
        var inComment = false

        let source = markdown.first == "\u{FEFF}" ? markdown.dropFirst() : markdown[...]
        let lines = source.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
        for rawLine in lines {
            var line = Line(rawLine)
            var matched = 0
            for container in containers {
                guard line.consume(container) else { break }
                matched += 1
            }
            if matched < containers.count {
                let departed = containers.dropFirst(matched)
                // Blank lines can remain in a list, but a quote needs an explicit marker.
                if rawLine.allSatisfy(isSpacing), !departed.contains(.quote) { continue }
                containers.removeLast(departed.count)
                fence = nil
                inComment = false
            }
            var baseColumn = line.column
            line.consumeSpacing()
            guard !line.text.isEmpty else { continue }
            if let openFence = fence {
                if openFence.closes(with: line, after: baseColumn) { fence = nil }
                continue
            }
            if inComment {
                inComment = endsInComment(line.text, alreadyOpen: true)
                continue
            }

            var acceptsCheckbox = false
            while line.column - baseColumn <= 3 {
                if line.consumeQuoteMarker() {
                    containers.append(.quote)
                    baseColumn = line.column
                    line.consumeSpacing()
                    acceptsCheckbox = false
                } else if let marker = line.consumeListMarker() {
                    containers.append(.list(width: marker.contentColumn - baseColumn))
                    baseColumn = marker.contentColumn
                    acceptsCheckbox = marker.isUnordered
                } else {
                    break
                }
            }
            guard line.column - baseColumn <= 3 else { continue }
            if let openFence = Fence(opening: line.text) {
                fence = openFence
                continue
            }
            if acceptsCheckbox, let isChecked = checkbox(in: line.text) {
                total += 1
                if isChecked { completed += 1 }
            }
            inComment = endsInComment(line.text)
        }
        return total == 0 ? nil : TodoProgress(completed: completed, total: total)
    }

    private static func checkbox(in text: Substring) -> Bool? {
        var characters = text.makeIterator()
        guard characters.next() == "[", let mark = characters.next(), characters.next() == "]" else {
            return nil
        }
        if let next = characters.next(), !isSpacing(next) { return nil }
        switch mark {
        case "x", "X": return true
        case " ", "\t": return false
        default: return nil
        }
    }

    private static func isSpacing(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    private static func endsInComment(_ source: Substring, alreadyOpen: Bool = false) -> Bool {
        guard alreadyOpen || source.contains("<!--") else { return false }
        var text = source
        var isOpen = alreadyOpen
        while !text.isEmpty {
            if isOpen {
                guard let close = text.range(of: "-->") else { return true }
                text = text[close.upperBound...]
                isOpen = false
                continue
            }
            guard let special = text.firstIndex(where: { $0 == "`" || $0 == "\\" || $0 == "<" }) else { break }
            text = text[special...]
            if text.first == "\\" {
                text = text.dropFirst()
                if text.first == "\\" || text.first == "`" || text.first == "<" { text = text.dropFirst() }
            } else if text.first == "`" {
                let ticks = text.prefix(while: { $0 == "`" }).count
                text = text.dropFirst(ticks)
                // An unmatched delimiter is plain text. Skip only a real inline code span.
                if let end = closingBackticks(in: text, count: ticks) { text = text[end...] }
            } else if text.hasPrefix("<!--") {
                text = text.dropFirst(4)
                isOpen = true
            } else {
                text = text.dropFirst()
            }
        }
        return isOpen
    }

    private static func closingBackticks(in text: Substring, count: Int) -> String.Index? {
        var suffix = text
        while let start = suffix.firstIndex(of: "`") {
            let run = suffix[start...].prefix(while: { $0 == "`" })
            if run.count == count { return run.endIndex }
            suffix = suffix[run.endIndex...]
        }
        return nil
    }

    private struct Fence {
        let delimiter: Character
        let length: Int

        init?(opening text: Substring) {
            guard let delimiter = text.first, delimiter == "`" || delimiter == "~" else { return nil }
            let run = text.prefix(while: { $0 == delimiter })
            guard run.count >= 3 else { return nil }
            if delimiter == "`", text[run.endIndex...].contains("`") { return nil }
            self.delimiter = delimiter
            length = run.count
        }

        func closes(with line: Line, after column: Int) -> Bool {
            guard line.column - column <= 3 else { return false }
            let run = line.text.prefix(while: { $0 == delimiter })
            return run.count >= length && line.text[run.endIndex...].allSatisfy(isSpacing)
        }
    }

    private enum Container: Equatable {
        case quote
        case list(width: Int)
    }

    private struct Line {
        var text: Substring
        var column = 0
        private var pendingTab = 0

        init(_ text: Substring) { self.text = text }

        mutating func consumeSpacing(upTo limit: Int = .max) {
            while column < limit {
                if pendingTab == 0 {
                    guard let next = text.first, isSpacing(next) else { break }
                    pendingTab = next == "\t" ? 4 - column % 4 : 1
                    text = text.dropFirst()
                }
                let advance = min(pendingTab, limit - column)
                pendingTab -= advance
                column += advance
            }
        }

        mutating func consume(_ container: Container) -> Bool {
            var candidate = self
            switch container {
            case .list(let width):
                let target = column + width
                candidate.consumeSpacing(upTo: target)
                guard candidate.column == target else { return false }
            case .quote:
                candidate.consumeSpacing()
                guard candidate.column - column <= 3, candidate.consumeQuoteMarker() else { return false }
            }
            self = candidate
            return true
        }

        mutating func consumeQuoteMarker() -> Bool {
            guard text.first == ">" else { return false }
            text = text.dropFirst()
            column += 1
            consumeSpacing(upTo: column + 1)
            return true
        }

        struct Marker {
            let isUnordered: Bool
            let contentColumn: Int
        }

        mutating func consumeListMarker() -> Marker? {
            guard let first = text.first else { return nil }
            let isUnordered = first == "-" || first == "*" || first == "+"
            var markerWidth = 1
            if !isUnordered {
                let digits = text.prefix(while: { $0.isASCII && $0.isNumber })
                guard (1...9).contains(digits.count),
                      let suffix = text[digits.endIndex...].first, suffix == "." || suffix == ")" else { return nil }
                markerWidth += digits.count
            }
            let rest = text.dropFirst(markerWidth)
            if let first = rest.first, !isSpacing(first) { return nil }
            text = rest
            column += markerWidth
            let markerEnd = column
            consumeSpacing()
            let beginsCode = column - markerEnd > 4
            let contentColumn = text.isEmpty || beginsCode ? markerEnd + 1 : column
            return Marker(isUnordered: isUnordered, contentColumn: contentColumn)
        }
    }
}
