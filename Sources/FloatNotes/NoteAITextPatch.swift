import Foundation

/// Maps the staged editor change onto the exact file. Re-serialization of
/// untouched Markdown is never used to replace an independently formatted file.
struct NoteAITextPatch {
    let result: String
    let offsetAfter: Int
    let removed: Data
    let inserted: Data

    static func apply(before: String, after: String, to original: String) -> Self? {
        let old = Array(before)
        let new = Array(after)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        let oldEnd = old.count - suffix
        let removed = String(old[prefix..<oldEnd])
        let inserted = String(new[prefix..<(new.count - suffix)])
        guard !removed.isEmpty || !inserted.isEmpty else { return nil }

        let range: Range<String.Index>
        var replacement = inserted
        if before == original {
            range = original.index(original.startIndex, offsetBy: prefix)..<original.index(original.startIndex, offsetBy: oldEnd)
        } else if removed.isEmpty && prefix == 0 {
            range = original.startIndex..<original.startIndex
            if let last = replacement.last, !last.isWhitespace, !original.isEmpty { replacement += "\n\n" }
        } else if removed.isEmpty && suffix == 0 {
            range = original.endIndex..<original.endIndex
            if !original.isEmpty {
                if !original.hasSuffix("\n"), let first = replacement.first, first.isNewline { replacement = "\n" + replacement }
                else if let first = replacement.first, !first.isWhitespace { replacement = "\n\n" + replacement }
            }
        } else {
            let left = String(old[max(0, prefix - 40)..<prefix])
            let right = String(old[oldEnd..<min(old.count, oldEnd + 40)])
            let context = left + removed + right
            guard !context.isEmpty, let match = original.range(of: context),
                  original.range(of: context, range: original.index(after: match.lowerBound)..<original.endIndex) == nil else { return nil }
            let start = original.index(match.lowerBound, offsetBy: left.count)
            range = start..<original.index(start, offsetBy: removed.count)
        }
        let offset = original[..<range.lowerBound].utf8.count
        let result = original.replacingCharacters(in: range, with: replacement)
        return .init(result: result, offsetAfter: offset, removed: Data(original[range].utf8), inserted: Data(replacement.utf8))
    }
}
