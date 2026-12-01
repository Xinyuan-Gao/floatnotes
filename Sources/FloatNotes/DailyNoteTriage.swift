import Foundation

/// 今日笔记里的一条摘录
struct DailyEntry: Identifiable, Hashable {
    struct ID: Hashable {
        let raw: String
        let occurrence: Int
    }

    let id: ID
    var raw: String { id.raw }
    let heading: String
    let time: String
    let title: String
    let url: String?
    let preview: String
}

struct ParsedDaily {
    var header: String = ""
    var entries: [DailyEntry] = []
}

enum DailyNoteTriage {
    private struct Section {
        let entry: DailyEntry
        let range: Range<String.Index>
    }

    static func parse(_ content: String) -> ParsedDaily {
        let sections = sections(in: content)
        let end = sections.first?.range.lowerBound ?? content.endIndex
        let header = content[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedDaily(header: header, entries: sections.map(\.entry))
    }

    private static func sections(in content: String) -> [Section] {
        let headings = content.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.hasPrefix("## ") }.map(\.startIndex)
        var counts: [String: Int] = [:]
        return headings.enumerated().compactMap { index, start in
            let end = index + 1 < headings.count ? headings[index + 1] : content.endIndex
            let range = start..<end
            let raw = content[range].trimmingCharacters(in: .whitespacesAndNewlines)
            let occurrence = counts[raw, default: 0]
            counts[raw] = occurrence + 1
            return makeEntry(raw, occurrence: occurrence).map { Section(entry: $0, range: range) }
        }
    }

    private static func makeEntry(_ raw: String, occurrence: Int) -> DailyEntry? {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        guard let heading = lines.first, heading.hasPrefix("## ") else { return nil }
        let rest = heading.dropFirst(3).trimmingCharacters(in: .whitespaces)
        var time = ""
        var title = rest
        if let marker = rest.range(of: " · ") {
            time = String(rest[..<marker.lowerBound])
            title = String(rest[marker.upperBound...])
        }

        let body = lines.dropFirst().joined(separator: "\n")
        return DailyEntry(id: .init(raw: raw, occurrence: occurrence), heading: String(heading),
                          time: time, title: title, url: firstURL(in: body), preview: makePreview(body))
    }

    private static func firstURL(in body: String) -> String? {
        guard let range = body.range(of: "](http") else { return nil }
        let start = body.index(range.lowerBound, offsetBy: 2)
        guard let end = body[start...].firstIndex(of: ")") else { return nil }
        return String(body[start..<end])
    }

    private static func makePreview(_ body: String) -> String {
        let parts = body.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(">") else { return nil }
            var text = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            for marker in ["**", "`", "*", "__"] { text = text.replacingOccurrences(of: marker, with: "") }
            return text.isEmpty ? nil : text
        }
        let joined = parts.joined(separator: " ")
        return joined.count > 90 ? String(joined.prefix(90)) + "…" : joined
    }

    struct ArchiveGroup {
        let entries: [DailyEntry]
        let targetID: String
        let allowsCreation: Bool
        var requiresNew = false
    }

    struct ArchiveResult {
        var moved = 0
        var failed: Int
        let targetID: String
        var message: String? = nil
        var movedIDs: Set<DailyEntry.ID> = []
        var operationID: UUID?
    }

    /// 局部复制已经落盘时，记录两篇笔记的原始与预期状态。恢复仅处理这两份确切的版本。
    private struct PendingArchive: Codable {
        let dailyID: String
        let targetID: String
        let originalDaily: String
        let updatedDaily: String
        let originalTarget: String?
        let updatedTarget: String
    }

    static func pendingNoteIDs() -> Set<String> {
        let path = NoteStore.shared.root.appendingPathComponent(".floatnotes-pending-archive.json")
        guard let data = try? Data(contentsOf: path),
              let pending = try? JSONDecoder().decode(PendingArchive.self, from: data),
              validID(pending.dailyID), validID(pending.targetID) else { return [] }
        return [pending.dailyID, pending.targetID]
    }

    private enum ArchiveError: LocalizedError {
        case invalidTarget
        case sourceChanged
        case recovery
        case writeTarget
        case writeDaily

        var errorDescription: String? {
            switch self {
            case .invalidTarget: return "归档目标无效或已被移走。"
            case .sourceChanged: return "今日笔记已改动，请重新核对选中的条目。"
            case .recovery: return "上次归档尚未完成，请检查今日笔记和目标笔记后重试。"
            case .writeTarget: return "目标笔记写入失败，原摘录已保留。"
            case .writeDaily: return "今日笔记写入失败，原摘录已保留。"
            }
        }
    }

    @discardableResult
    static func archive(entries: [DailyEntry], from dailyID: String, to targetID: String,
                        dateString: String) -> ArchiveResult {
        archive(groups: [.init(entries: entries, targetID: targetID, allowsCreation: true)],
                from: dailyID, dateString: dateString)[0]
    }

    static func archive(groups: [ArchiveGroup], from dailyID: String, dateString: String,
                        reviewedCounts: [String: Int]? = nil,
                        expectedVersions: [String: ReversibleOperation.Snapshot]? = nil,
                        expectedLibraryID: UUID? = nil, aiDerived: Bool = false) -> [ArchiveResult] {
        let notes = NoteStore.shared
        var results = groups.map { ArchiveResult(failed: $0.entries.count, targetID: $0.targetID) }
        do {
            guard let library = notes.appearanceLibraryID(create: true),
                  expectedLibraryID == nil || expectedLibraryID == library else {
                throw LibraryOperations.Failure.libraryChanged
            }
            let targets = groups.map(\.targetID)
            guard !groups.isEmpty, validID(dailyID), targets.allSatisfy(validID), !targets.contains(dailyID),
                  Set(targets).count == targets.count else { throw ArchiveError.invalidTarget }
            try recoverLegacyArchive()
            for id in [dailyID] + targets {
                guard notes.flushPendingWrite(for: id) else { throw LibraryOperations.Failure.versionChanged(id) }
            }
            let source = try checkedSnapshot(dailyID, versions: expectedVersions)
            guard source.data != nil else { throw ArchiveError.sourceChanged }
            let daily = try LibraryOperations.markdown(source)
            let parts = sections(in: daily)
            let counts = Dictionary(grouping: parts, by: { $0.entry.raw }).mapValues(\.count)
            var changes: [ReversibleOperation.Change] = []
            var affected: Set<DailyEntry.ID> = []
            var references = DraftAttachmentReferences.inMarkdown(daily)
            for (index, group) in groups.enumerated() {
                let requested = Set(group.entries.map(\.id))
                let matched = parts.filter { requested.contains($0.entry.id) }
                let eligible = matched.filter { part in reviewedCounts.map { $0[part.entry.raw] == counts[part.entry.raw] } ?? true }
                guard !requested.isEmpty, requested.count == group.entries.count,
                      eligible.count == requested.count, affected.isDisjoint(with: requested) else {
                    throw ArchiveError.sourceChanged
                }
                let snapshot = try checkedSnapshot(group.targetID, versions: expectedVersions)
                guard snapshot.data != nil || group.allowsCreation else { throw ArchiveError.invalidTarget }
                guard !group.requiresNew || snapshot.data == nil else { throw ArchiveError.invalidTarget }
                var target = try LibraryOperations.markdown(snapshot)
                references.formUnion(DraftAttachmentReferences.inMarkdown(target))
                if target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { target = "# \(group.targetID)\n" }
                if !target.hasSuffix("\n") { target += "\n" }
                target += "\n" + eligible.map { reheaded($0.entry, dateString: dateString) }.joined(separator: "\n\n") + "\n"
                references.formUnion(DraftAttachmentReferences.inMarkdown(target))
                changes.append(.init(target: .note(group.targetID), before: snapshot.data, after: Data(target.utf8),
                                     expectedVersion: snapshot.version))
                affected.formUnion(requested)
                results[index].movedIDs = requested
            }
            let cleaned = removing(parts.filter { affected.contains($0.entry.id) }, from: daily)
            changes.append(.init(target: .note(dailyID), before: source.data, after: Data(cleaned.utf8),
                                 expectedVersion: source.version))
            let record = try LibraryOperations.shared.commit(.init(libraryID: library,
                kind: aiDerived ? .archiveAI : .archive, title: "归档今日摘录 · " + targets.joined(separator: "、"),
                changes: changes, attachmentReferences: references))
            for index in results.indices {
                results[index].moved = results[index].movedIDs.count
                results[index].failed = 0
                results[index].operationID = record.operationID
            }
        } catch {
            for index in results.indices {
                results[index].movedIDs = []
                results[index].message = error.localizedDescription
            }
        }
        return results
    }

    static func trash(entries: [DailyEntry], from dailyID: String, expectedLibraryID: UUID,
                      expectedVersions: [String: ReversibleOperation.Snapshot]? = nil) throws -> UUID {
        guard NoteStore.shared.appearanceLibraryID() == expectedLibraryID else {
            throw LibraryOperations.Failure.libraryChanged
        }
        let snapshot = try checkedSnapshot(dailyID, versions: expectedVersions)
        let original = try LibraryOperations.markdown(snapshot)
        let ids = Set(entries.map(\.id))
        let matched = sections(in: original).filter { ids.contains($0.entry.id) }
        guard !ids.isEmpty, matched.count == ids.count else { throw ArchiveError.sourceChanged }
        let updated = removing(matched, from: original)
        return try LibraryOperations.shared.commit(.init(libraryID: expectedLibraryID, kind: .trash,
            title: "移入废纸篓 · 今日摘录", changes: [.init(target: .note(dailyID), before: snapshot.data,
                after: Data(updated.utf8), expectedVersion: snapshot.version)],
            attachmentReferences: DraftAttachmentReferences.inMarkdown(original))).operationID
    }

    private static func checkedSnapshot(_ id: String, versions: [String: ReversibleOperation.Snapshot]?) throws
        -> ReversibleOperation.Snapshot {
        let observed = try NoteStore.shared.aiSnapshot(id)
        if let versions, versions[id] != observed { throw LibraryOperations.Failure.versionChanged(id) }
        return observed
    }

    static func recoverLegacyArchive() throws {
        let store = NoteStore.shared
        let journal = store.root.appendingPathComponent(".floatnotes-pending-archive.json")
        guard try recover(journal, store: store) else { throw ArchiveError.recovery }
    }

    private static func recover(_ journal: URL, store: NoteStore) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: journal.path) else { return true }
        let pending = try JSONDecoder().decode(PendingArchive.self, from: Data(contentsOf: journal))
        guard validID(pending.dailyID), validID(pending.targetID), pending.dailyID != pending.targetID,
              store.flushPendingWrite(for: pending.dailyID), store.flushPendingWrite(for: pending.targetID) else { return false }
        let daily = try readNote(pending.dailyID, store: store)
        let target = try readNote(pending.targetID, store: store)

        if daily == pending.originalDaily, target == pending.updatedTarget {
            if let before = pending.originalTarget {
                guard store.replaceAll(pending.targetID, with: before) else { return false }
            } else {
                store.delete(pending.targetID)
                guard try readNote(pending.targetID, store: store) == nil else { return false }
            }
        } else if !(daily == pending.originalDaily && target == pending.originalTarget)
                    && !(daily == pending.updatedDaily && target == pending.updatedTarget) {
            return false
        }
        try files.removeItem(at: journal)
        return true
    }

    private static func validID(_ id: String) -> Bool {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        return !id.isEmpty && !id.hasPrefix(".") && id.rangeOfCharacter(from: invalid) == nil
    }

    private static func readNote(_ id: String, store: NoteStore) throws -> String? {
        guard validID(id) else { throw ArchiveError.invalidTarget }
        let file = store.url(for: id)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw ArchiveError.invalidTarget }
        return try String(contentsOf: file, encoding: .utf8)
    }

    static func reheaded(_ entry: DailyEntry, dateString: String) -> String {
        let date = entry.time.isEmpty ? dateString : "\(dateString) \(entry.time)"
        let body = entry.raw.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
        return "## \(date) · \(entry.title)\n" + DraftAttachmentReferences.portableBody(body)
    }

    static func remove(entries: [DailyEntry], from content: String) -> String {
        let ids = Set(entries.map(\.id))
        return removing(sections(in: content).filter { ids.contains($0.entry.id) }, from: content)
    }

    private static func removing(_ sections: [Section], from content: String) -> String {
        var result = ""
        var cursor = content.startIndex
        for section in sections {
            result += content[cursor..<section.range.lowerBound]
            cursor = section.range.upperBound
        }
        result += content[cursor...]
        return result
    }
}
