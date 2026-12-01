import Foundation

/// Resolves only identifiers present in the immutable batch that produced this answer.
enum MultimodalEvidence {
    struct Reference: Equatable, Sendable {
        let label: String
        let number: Int
        let annotationID: String?
        let locatable: Bool
    }

    struct Section: Equatable, Sendable {
        let title: String
        var body: String
    }

    private static let figurePattern = try! NSRegularExpression(
        pattern: #"图[ \t]*([0-9０-９]+)(?:[ \t]*(?:::|#|[：:·][ \t]*标注)[ \t]*(?:标注[ \t]*)?([^\s,，。；;：！？?!、·#()（）\[\]【】「」]*))?"#
    )

    static func references(in text: String, figures: [Int: Set<String>]) -> [Reference] {
        var seen: Set<String> = []
        return figurePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let extent = Range(match.range, in: text), let digits = Range(match.range(at: 1), in: text) else { return nil }
            let label = String(text[extent])
            let ascii = text[digits].compactMap(\.wholeNumberValue).map(String.init).joined()
            let n = Int(ascii) ?? 0
            let annotation = Range(match.range(at: 2), in: text).map { String(text[$0]) }
            guard seen.insert("\(n)|\(annotation ?? "")|\(n == 0 ? label : "")").inserted else { return nil }
            let valid = figures[n].map { ids in annotation.map(ids.contains) ?? true } ?? false
            return Reference(label: label, number: n, annotationID: annotation, locatable: valid)
        }
    }

    static func sections(in answer: String) -> [Section] {
        let headings = ["单图可见事实", "跨图差异", "推断", "看不清之处"]
        var output: [Section] = []
        var current = Section(title: "回答正文", body: "")
        for line in answer.components(separatedBy: .newlines) {
            let label = line.trimmingCharacters(in: CharacterSet(charactersIn: " #*：:\t"))
            let heading = label == "单图事实" ? "单图可见事实" : label
            if headings.contains(heading) {
                if !current.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { output.append(current) }
                current = Section(title: heading, body: "")
            } else {
                if !current.body.isEmpty { current.body += "\n" }
                current.body += line
            }
        }
        if !current.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { output.append(current) }
        return output
    }

    /// The model supplies narration. Only the transaction supplies actual attachment links.
    static func safeMarkdown(_ answer: String) -> String {
        answer
            .replacingOccurrences(of: #"(?m)^[ \t]*\[[^\]\r\n]+\]:[^\r\n]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"!?(\[[^\]\r\n]*\])\([^\r\n)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?:(?:file|floatnotes)://|/Users/|/private/)[^\s<>()\[\]]+"#,
                                  with: "〈本地路径〉", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
