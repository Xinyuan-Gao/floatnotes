import AppKit

// MARK: - 附件垃圾回收

/// Scanning, review and moving an attachment are separate operations. A second
/// scan intersects the reviewed fingerprints with the current unreferenced set.
@MainActor
enum AttachmentGC {
    struct Result {
        var scannedNotes = 0
        var totalAttachments = 0
        var removed = 0
        var removedBytes: Int64 = 0
        var removedNames: [String] = []
        var blockedReason: String?
        fileprivate var versions: [String: ReversibleOperation.FileVersion] = [:]
    }

    struct MarkdownProtection {
        let persisted: Set<String>
        let uncommitted: Set<String>
        let count: Int
    }

    static func markdownProtection(in notes: NoteStore) throws -> MarkdownProtection {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var enumerationError: Error?
        guard let files = FileManager.default.enumerator(at: notes.root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                    enumerationError = error
                    return false
                }) else { throw CocoaError(.fileReadNoPermission) }
        var disk: Set<String> = []
        var count = 0
        for case let url as URL in files {
            let attributes = try url.resourceValues(forKeys: keys)
            if attributes.isSymbolicLink == true {
                files.skipDescendants()
                if url.pathExtension.lowercased() == "md" { throw CocoaError(.fileReadUnsupportedScheme) }
                continue
            }
            if attributes.isDirectory == true && url == notes.attachmentsDir {
                files.skipDescendants()
                continue
            }
            guard attributes.isRegularFile == true && url.pathExtension.lowercased() == "md" else { continue }
            let snapshot = try ReversibleOperationStore.snapshot(at: url)
            guard snapshot.data != nil else { throw CocoaError(.fileReadNoSuchFile) }
            let text = try LibraryOperations.markdown(snapshot)
            disk.formUnion(DraftAttachmentReferences.inMarkdown(text))
            count += 1
        }
        if let enumerationError { throw enumerationError }
        let pending = notes.pendingMarkdown.reduce(into: Set<String>()) { refs, text in
            refs.formUnion(DraftAttachmentReferences.inMarkdown(text))
        }
        return MarkdownProtection(persisted: disk, uncommitted: pending, count: count)
    }

    /// Even a dry run must recover the journal before deciding what is unreferenced.
    static func collect(dryRun: Bool = true) -> Result {
        let operations = LibraryOperations.shared
        let notes = NoteStore.shared
        do {
            let scope = try operations.ready()
            try scope.recover()
            try DailyNoteTriage.recoverLegacyArchive()
            let library = scope.libraryID
            let markdown = try markdownProtection(in: notes)
            let drafts = try operations.drafts.protectedReferences(libraryID: library)
            let recoveries = try operations.recovery.protectedReferences(library: library)
            let journal = try scope.protectedAttachmentNames()
            let session = notes.sessionAttachmentNames
                .union(DraftInboxWindow.shared.unsavedAttachments(libraryID: library))
                .union(AIPopupPanel.protectedAttachmentMarkdown.flatMap { DraftAttachmentReferences.inMarkdown($0) })
                .union(TriageWindowController.shared.protectedAttachmentMarkdown.flatMap { DraftAttachmentReferences.inMarkdown($0) })
            let inputs = [markdown.persisted, markdown.uncommitted, drafts, recoveries, journal, session]
            let referenced = Set(inputs.flatMap { $0 }.map(canonicalName))
            let files = try FileManager.default.contentsOfDirectory(at: notes.attachmentsDir,
                            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                            options: [.skipsHiddenFiles])
            var result = Result(scannedNotes: markdown.count, totalAttachments: files.count)
            for file in files {
                let name = file.lastPathComponent
                guard !referenced.contains(canonicalName(name)),
                      DraftAttachmentReferences.validFilename(name),
                      let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      let version = try ReversibleOperationStore.snapshot(at: file).version else { continue }
                result.removed += 1
                result.removedBytes += Int64(info.fileSize ?? 0)
                result.removedNames.append(name)
                result.versions[name] = version
            }
            return dryRun ? result : trashReviewed(result, expectedLibraryID: library)
        } catch { return Result(blockedReason: error.localizedDescription) }
    }

    static func trashReviewed(_ reviewed: Result, expectedLibraryID: UUID) -> Result {
        let notes = NoteStore.shared
        guard notes.appearanceLibraryID() == expectedLibraryID else {
            return Result(blockedReason: LibraryOperations.Failure.libraryChanged.localizedDescription)
        }
        let current = collect()
        if current.blockedReason != nil { return current }
        var result = Result(scannedNotes: current.scannedNotes, totalAttachments: current.totalAttachments)
        for name in current.removedNames {
            guard let version = current.versions[name], reviewed.versions[name] == version else { continue }
            let file = notes.attachmentsDir.appendingPathComponent(name)
            do {
                let final = try ReversibleOperationStore.snapshot(at: file)
                guard final.version == version else { continue }
                try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                result.removed += 1
                result.removedBytes += Int64(final.data?.count ?? 0)
                result.removedNames.append(name)
            } catch { result.blockedReason = error.localizedDescription }
        }
        return result
    }

    private static func canonicalName(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.lowercased()
    }

    nonisolated static func referencedAttachments(in markdown: String) -> [String] {
        Array(DraftAttachmentReferences.inMarkdown(markdown))
    }
}

// MARK: - 剪贴板快照

/// 临时代用剪贴板时必须原样还回去 —— 而且要连富文本、图片、文件
/// 这些**非文本类型**一起还，只存一个字符串是不够的。
enum PasteboardSnapshot {
    typealias Items = [[NSPasteboard.PasteboardType: Data]]

    /// 临时打开用来追时序
    static var logger: ((String) -> Void)?

    static func capture() -> Items {
        let items = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let d = item.data(forType: type) { dict[type] = d }
            }
            return dict
        }
        logger?("capture \(items.count) 项 \(items.first?.keys.map(\.rawValue).joined(separator: ",") ?? "-")")
        return items
    }

    static func restore(_ snapshot: Items) {
        let pb = NSPasteboard.general
        pb.clearContents()
        guard !snapshot.isEmpty else {
            logger?("restore 跳过（快照为空）→ 剪贴板被清空")
            return
        }
        pb.writeObjects(snapshot.map { dict -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in dict { item.setData(data, forType: type) }
            return item
        })
        logger?("restore \(snapshot.count) 项 → 现在文本=\(pb.string(forType: .string)?.prefix(20) ?? "空")")
    }
}

// MARK: - 导出

enum NoteExporter {

    /// HTML → RTF（富文本）
    static func rtfData(fromHTML html: String) -> Data? {
        guard let data = html.data(using: .utf8) else { return nil }
        guard let attr = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil
        ) else { return nil }

        return try? attr.data(
            from: NSRange(location: 0, length: attr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
    }

    /// HTML → 纯文本
    static func plainText(fromHTML html: String) -> String? {
        guard let data = html.data(using: .utf8) else { return nil }
        guard let attr = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html,
                      .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil
        ) else { return nil }
        return attr.string
    }

    /// 写到用户选定的位置
    static func write(_ data: Data, suggestedName: String, type: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(suggestedName).\(type)"
        panel.canCreateDirectories = true
        guard panel.runMeetingSensitiveModal() == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            NSLog("[Export] 写入失败: \(error)")
            return nil
        }
    }

    /// 把 RTF 放进剪贴板（可以粘进飞书/Word 保留格式）
    static func copyRichText(html: String, plainFallback: String) {
        let pb = NSPasteboard.general
        pb.clearContents()

        if let rtf = rtfData(fromHTML: html) {
            pb.declareTypes([.rtf, .string], owner: nil)
            pb.setData(rtf, forType: .rtf)
            pb.setString(plainFallback, forType: .string)
        } else {
            pb.setString(plainFallback, forType: .string)
        }
    }
}

// MARK: - 搜索

struct SearchHit {
    var id: String
    var snippet: String
    var score: Int
    var modified: Date
}

enum NoteSearch {

    static func search(_ query: String, limit: Int = 30) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        var hits: [SearchHit] = []
        for note in NoteStore.shared.allNotes() {
            let titleHit = note.id.range(of: q, options: .caseInsensitive) != nil
            let bodyHit = note.content.range(of: q, options: .caseInsensitive)

            guard titleHit || bodyHit != nil else { continue }

            var score = 0
            if titleHit { score += 100 }
            if bodyHit != nil { score += 10 }

            let snippetText = bodyHit.map { Self.snippet(around: $0, in: note.content, query: q) }
                ?? String(note.content.prefix(80))

            hits.append(SearchHit(id: note.id, snippet: snippetText,
                                  score: score, modified: note.modified))
        }

        return hits
            .sorted { ($0.score, $0.modified) > ($1.score, $1.modified) }
            .prefix(limit)
            .map { $0 }
    }

    /// 截取命中位置附近的一小段
    private static func snippet(around range: Range<String.Index>,
                                in text: String, query: String) -> String {
        let pad = 34
        let start = text.index(range.lowerBound, offsetBy: -pad,
                               limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: pad,
                             limitedBy: text.endIndex) ?? text.endIndex
        var s = String(text[start..<end])
        s = s.replacingOccurrences(of: "\n", with: " ")
        s = s.split(separator: " ").joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + s + (end < text.endIndex ? "…" : "")
    }
}
