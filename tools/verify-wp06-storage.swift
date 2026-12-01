import Foundation

@main
enum WP06StorageCheck {
    static func main() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("wp06-storage-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let url = scratch.appendingPathComponent("note.md")
        try Data("original".utf8).write(to: url)
        let base = try ReversibleOperationStore.snapshot(at: url)
        try Data("external".utf8).write(to: url)
        do {
            try ReversibleOperationStore.publish(data: Data("local".utf8), to: url, expecting: base)
            fatalError("stale write unexpectedly succeeded")
        } catch {
            let verified0 = try Data(contentsOf: url) == Data("external".utf8)
        precondition(verified0)
        }
        let library = UUID()
        let records = NoteRecoveryStore(directory: scratch.appendingPathComponent("private"))
        let conflict = NoteWriteConflict(id: UUID(), libraryID: library, noteID: "note",
            before: Data("original".utf8), local: Data("![](attachments/local.pdf)".utf8),
            external: Data("![](attachments/外部%20文件.png)".utf8), updatedAt: Date())
        try records.save(conflict)
        let reopened = NoteRecoveryStore(directory: scratch.appendingPathComponent("private"))
        let verified1 = try reopened.list(library: library) == [conflict]
        precondition(verified1)
        let verified2 = try reopened.list(library: UUID()).isEmpty
        precondition(verified2)
        let references = try reopened.protectedReferences(library: library)
        precondition(Set(["local.pdf", "外部 文件.png"]).isSubset(of: references))
        let attributes = try FileManager.default.attributesOfItem(atPath: reopened.url(for: conflict).path)
        precondition(attributes[.posixPermissions] as? Int == 0o600)
        let copy = scratch.appendingPathComponent("recovered.md")
        try reopened.export(conflict, to: copy)
        let verified3 = try String(contentsOf: copy, encoding: .utf8) == "![](attachments/local.pdf)"
        precondition(verified3)
        let verified4 = try String(contentsOf: url, encoding: .utf8) == "external"
        precondition(verified4)
        let formatted = "# 旧标题\n\nObsidian *markup*"
        let plan = NoteAITextPatch.apply(before: "# 旧标题\n\nObsidian *markup*\n",
                                        after: "# 旧标题\n\nObsidian *markup*\n\nAI\n", to: formatted)
        precondition(plan?.result == formatted + "\n\nAI\n")
        print("PASS affected span applied to exact file bytes without reserializing untouched Markdown")
        print("PASS checked write preserves concurrent external content; durable recovery copy protects attachments and bytes")
    }
}
