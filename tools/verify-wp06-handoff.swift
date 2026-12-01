import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

private typealias Operation = ReversibleOperation
private typealias Engine = ReversibleOperationStore

@main
enum WP06HandoffCheck {
    private struct Failure: Error, CustomStringConvertible { let description: String }

    private struct Scope {
        let base: URL
        let libraryID: UUID
        let root: URL
        let metadata: URL

        init(base: URL, libraryID: UUID, name: String = "notes") {
            self.base = base
            self.libraryID = libraryID
            root = base.appendingPathComponent(name, isDirectory: true)
            metadata = base.appendingPathComponent("private", isDirectory: true)
        }

        var drafts: DraftLifecycleStore { .init(directory: metadata) }
        var operation: Engine { .init(libraryID: libraryID, root: root, privateDirectory: metadata) }
    }

    static func main() {
        do {
            if CommandLine.arguments.count == 6 { try child() }
            else { try run() }
        } catch {
            fputs("FAIL \(error)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ context: String) throws {
        if try !condition() { throw Failure(description: context) }
    }

    private static func requireValue<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(description: description) }
        return value
    }

    private static func rejected(_ description: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw Failure(description: description)
    }

    private static func run() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("wp06-handoff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let scope = Scope(base: base, libraryID: UUID())
        let sibling = Scope(base: base, libraryID: UUID(), name: "other-notes")
        for place in [scope.root, sibling.root] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }

        let time = Date(timeIntervalSince1970: 1_810_000_000)
        let noteName = "同名主题"
        let note = Operation.Target.note(noteName)
        let originalMarkdown = Data("# 原笔记\n\n留在这里的内容。\n".utf8)
        let siblingMarkdown = Data("# 另一库内的同名目标\n".utf8)
        try originalMarkdown.write(to: scope.root.appendingPathComponent(noteName + ".md"))
        try siblingMarkdown.write(to: sibling.root.appendingPathComponent(noteName + ".md"))
        let photo1 = "第一 张.png"
        let raw = "original second.png"
        let redacted = "treated second.png"
        let media = [photo1: try samplePNG(red: 1, green: 0, blue: 0),
                     raw: try samplePNG(red: 0, green: 1, blue: 0),
                     redacted: try samplePNG(red: 0, green: 0, blue: 1)]
        let incoming = DraftRecord(
            libraryID: scope.libraryID, title: "两张图的短记", body: "用户审核的正文。\n![](file:///Users/test/Screen.png)",
            assets: [.init(filename: photo1, caption: "出处 A", figureNumber: 1),
                     .init(filename: raw, redactedFilename: redacted, useRedacted: true, caption: "出处 B", figureNumber: 2)],
            source: .init(appName: "示例应用", url: "https://example.invalid/sources", includeApp: true, includeURL: false),
            aiLabels: ["趋势", "确认"], isAIGenerated: true, now: time
        )

        // This test's serialized file contains only synthetic payloads and is an out-of-process
        // confirmation receipt. The launched tool validates its canonical sandbox before reading it.
        let creation = try scope.drafts.prepareCreate(incoming)
        let create = Operation(libraryID: scope.libraryID, kind: .createDraft, title: "确认保存 AI 草稿",
            changes: media.sorted { $0.key < $1.key }.map { name, png in
                .init(target: .attachment(name), before: nil, after: png)
            } + [.init(target: .state(creation.filename), before: creation.before, after: creation.after)],
            attachmentReferences: incoming.referencedAttachments, date: time)
        try runChild(scope, action: "commit", operation: create)
        try expect(try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).raw == creation.after,
                   "created draft survives child exit")
        for (asset, expected) in media {
            try expect(try scope.operation.snapshot(.attachment(asset)).data == expected, "restore original asset \(asset)")
        }
        try runChild(scope, action: "undo", operation: create)
        try expect(try scope.drafts.entries(in: scope.libraryID).isEmpty, "undo AI draft yields exact absent preimage")
        for (name, bytes) in media {
            try expect(try scope.operation.snapshot(.attachment(name)).data == bytes,
                       "undo AI draft detaches the record and preserves shared bytes for reference-based cleanup")
        }
        try expect(try scope.operation.protectedAttachmentNames().isSuperset(of: media.keys),
                   "undo history still protects formerly referenced images")
        let late = try scope.operation.commit(create)
        try expect(late.status == .undone, "repeat creation ID cannot re-add the draft")
        print("PASS confirmed AI draft, process restart and persistent Undo restore absent draft with history-protected image files")

        // The explicitly saved new draft can reuse already verified byte-identical media.
        let repeated = Operation(libraryID: scope.libraryID, kind: .createDraft, title: "再次明确确认保存",
            changes: [.init(target: .state(creation.filename), before: creation.before, after: creation.after)],
            attachmentReferences: incoming.referencedAttachments, date: time)
        try runChild(scope, action: "commit", operation: repeated)
        let draftBefore = try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id)
        let targetBefore = try scope.operation.snapshot(note)
        let opID = UUID()
        let target = DraftArchiveTarget(noteID: noteName, operationID: opID)
        let archived = try requireValue(scope.drafts.prepare(id: incoming.id, libraryID: scope.libraryID,
            expectedRevision: incoming.revision, command: .archive(target, edit: incoming.edit), now: time + 1), "archive draft layer")
        let after = try requireValue(archived.afterRecord, "archived state")
        let handoff = try DraftHandoff.markdown(after)
        let rendered = Data((String(decoding: originalMarkdown, as: UTF8.self) + "\n" + handoff).utf8)
        let archive = Operation(operationID: opID, libraryID: scope.libraryID, kind: .archiveAI, title: "确认图文归档",
            changes: [.init(target: note, before: targetBefore.data, after: rendered, expectedVersion: targetBefore.version),
                      .init(target: .state(archived.filename), before: archived.before, after: archived.after)],
            attachmentReferences: incoming.referencedAttachments.union(DraftAttachmentReferences.inMarkdown(handoff)), date: time + 1)

        try runChild(scope, action: "interrupt", operation: archive)
        try expect(try scope.operation.snapshot(note).data == rendered, "target write observed before interrupted source update")
        try expect(try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).raw == draftBefore.raw,
                   "source draft retained during target-first publish")
        try runChild(scope, action: "recover", operation: archive)
        try runChild(scope, action: "commit", operation: archive)
        try expect(try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).raw == archived.after,
                   "recovery applies exactly one archived source state")
        try expect(try scope.operation.snapshot(note).data == rendered, "idempotent recovery target exact bytes")
        try rejected("cross-library replay") { _ = try sibling.operation.commit(archive) }
        try expect(try sibling.operation.snapshot(note).data == siblingMarkdown, "same-title other library unchanged")

        let result = String(decoding: rendered, as: UTF8.self)
        try expect(result.contains("AI 辅助生成") && result.contains("来源应用：示例应用") && result.contains("UTC")
                    && !result.contains("/Users/test") && !result.contains("example.invalid") && !result.contains(raw),
                   "confirmed provenance and selected redacted media only")
        let links = DraftAttachmentReferences.inMarkdown(result)
        try expect(links.isSuperset(of: [photo1, redacted]) && !links.contains(raw), "two portable names")
        for chosen in [photo1, redacted] {
            let expected = try requireValue(media[chosen], "expected PNG")
            let relative = try requireValue(DraftHandoff.attachmentLink(chosen)?.removingPercentEncoding, "decoded portable URI")
            let resolved = scope.root.appendingPathComponent(relative)
            let source = try requireValue(CGImageSourceCreateWithURL(resolved as CFURL, nil), "open portable PNG")
            try expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil && (try Data(contentsOf: resolved)) == expected,
                       "external path repeatedly reads byte-identical PNG \(chosen)")
        }
        print("PASS interrupted target-first archive, recovered source state, idempotent commit, cross-library guard and two readable PNG locations")

        try runChild(scope, action: "undo", operation: archive)
        try runChild(scope, action: "undo", operation: archive)
        try expect(try scope.operation.snapshot(note).data == targetBefore.data, "Undo target byte restoration")
        try expect(try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).raw == draftBefore.raw,
                   "Undo draft state and provenance byte restoration")
        for (name, png) in media {
            try expect(try scope.operation.snapshot(.attachment(name)).data == png, "Undo keeps preexisting attachment bytes")
        }
        print("PASS restart Undo and duplicate Undo restore exact note, draft metadata, references and image bytes")

        // Archive the restored source again, then exercise draft recovery and the 30-day cleanable
        // rule with another scratch item. Shared assets continue to belong to the recorded note.
        let opAgainID = UUID()
        let again = try requireValue(scope.drafts.prepare(id: incoming.id, libraryID: scope.libraryID,
            expectedRevision: incoming.revision, command: .archive(.init(noteID: noteName, operationID: opAgainID), edit: incoming.edit),
            now: time + 2), "re-archive")
        let nowTarget = try scope.operation.snapshot(note)
        let archiveAgain = Operation(operationID: opAgainID, libraryID: scope.libraryID, kind: .archiveAI, title: "确认再归档",
            changes: [.init(target: note, before: nowTarget.data, after: rendered, expectedVersion: nowTarget.version),
                      .init(target: .state(again.filename), before: again.before, after: again.after)],
            attachmentReferences: incoming.referencedAttachments, date: time + 2)
        _ = try scope.operation.commit(archiveAgain)
        let archivedRecord = try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).record
        let trash = try requireValue(scope.drafts.prepare(id: incoming.id, libraryID: scope.libraryID,
            expectedRevision: archivedRecord.revision, command: .trash, now: time + 3), "soft delete source record")
        let discard = stateOperation(scope, mutation: trash, kind: .trash)
        try runChild(scope, action: "commit", operation: discard)
        let trashRecord = try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).record
        try expect(try scope.drafts.protectedReferences(libraryID: scope.libraryID).isSuperset(of: [photo1, redacted]),
                   "trash record and archive note both preserve references")
        let overdue = time + 31 * 24 * 60 * 60
        let checked = try scope.drafts.planScan(libraryID: scope.libraryID, now: overdue, autoTrash: true) {
            $0.id == incoming.id ? [.formalNote, .undoHistory] : []
        }
        try expect(!checked.cleanupEligible.contains(incoming.id), "undo history/formal attachments protect cleanup")
        let restored = try requireValue(scope.drafts.prepare(id: incoming.id, libraryID: scope.libraryID,
            expectedRevision: trashRecord.revision, command: .restore, now: overdue), "restore trashed archival record")
        try runChild(scope, action: "commit", operation: stateOperation(scope, mutation: restored, kind: .restoreDraft))
        try expect(try scope.drafts.snapshot(libraryID: scope.libraryID, id: incoming.id).record.archiveTarget?.noteID == noteName,
                   "restore keeps archival destination")

        // An independently authored source with same image can remove its copy of the reference and
        // be purged after separate confirmations, while already-archived Markdown remains portable.
        let spare = DraftRecord(libraryID: scope.libraryID, title: "待清理源副本", body: "", assets: incoming.assets, now: time + 4)
        let spareCreate = try scope.drafts.prepareCreate(spare)
        try runChild(scope, action: "commit", operation: stateOperation(scope, mutation: spareCreate, kind: .draftState))
        var strip = spare.edit
        strip.assets.removeAll()
        let stripped = try requireValue(scope.drafts.prepare(id: spare.id, libraryID: scope.libraryID,
            expectedRevision: spare.revision, command: .save(strip), now: time + 5), "remove source images")
        try runChild(scope, action: "commit", operation: stateOperation(scope, mutation: stripped, kind: .draftState))
        let noAssets = try requireValue(stripped.afterRecord, "stripped state")
        let trashedSpare = try requireValue(scope.drafts.prepare(id: spare.id, libraryID: scope.libraryID,
            expectedRevision: noAssets.revision, command: .trash, now: time + 6), "move source copy to trash")
        try runChild(scope, action: "commit", operation: stateOperation(scope, mutation: trashedSpare, kind: .trash))
        let gone = try requireValue(trashedSpare.afterRecord, "trash source copy")
        try scope.operation.clearCommittedHistory()
        let permit = try requireValue(DraftLifecycle.authorizeCleanup(gone, now: overdue, protection: [],
            firstConfirmed: true, secondConfirmed: true), "second confirmation")
        let purge = try requireValue(scope.drafts.prepare(id: spare.id, libraryID: scope.libraryID,
            expectedRevision: gone.revision, command: .purge(permit), now: overdue), "purge source copy")
        // This represents explicit irreversible cleanup, separate from recoverable Undo history.
        try scope.drafts.commit(purge)
        try expect(try scope.drafts.entries(in: scope.libraryID).allSatisfy { $0.id != spare.id }, "source copy physically reclaimed")
        try expect(try scope.operation.snapshot(note).data == rendered, "permanent draft cleanup preserves rendered note")
        for name in [photo1, redacted] {
            try expect(try scope.operation.snapshot(.attachment(name)).data == media[name], "archived images remain after source cleanup")
        }
        print("PASS recoverable source trash and reopen, protection gates, separately confirmed source copy cleanup and readable archived images")
    }

    private static func stateOperation(_ scope: Scope, mutation: DraftMutation, kind: Operation.Kind) -> Operation {
        .init(libraryID: scope.libraryID, kind: kind, title: "确认草稿状态修改",
              changes: [.init(target: .state(mutation.filename), before: mutation.before, after: mutation.after)],
              attachmentReferences: (mutation.beforeRecord?.referencedAttachments ?? []).union(mutation.afterRecord?.referencedAttachments ?? []))
    }

    private static func runChild(_ scope: Scope, action: String, operation: Operation) throws {
        let receipt = scope.base.appendingPathComponent("receipt.json")
        try JSONEncoder().encode(operation).write(to: receipt, options: .atomic)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--isolated-child", scope.base.path, scope.libraryID.uuidString, action, receipt.lastPathComponent]
        try process.run()
        process.waitUntilExit()
        let expected = action == "interrupt" ? 117 : 0
        try expect(process.terminationReason == .exit && process.terminationStatus == expected,
                   "\(action) child exited \(process.terminationStatus), expected \(expected)")
    }

    private static func child() throws {
        let args = CommandLine.arguments
        let base = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard args[1] == "--isolated-child", base.deletingLastPathComponent().path == temp.path,
              base.lastPathComponent.hasPrefix("wp06-handoff-"), args[5] == "receipt.json",
              let library = UUID(uuidString: args[3]) else { throw Failure(description: "invalid child scope") }
        let scope = Scope(base: base, libraryID: library)
        let reviewed = try JSONDecoder().decode(Operation.self, from: Data(contentsOf: base.appendingPathComponent(args[5])))
        try expect(reviewed.libraryID == library, "child receives same library")
        switch args[4] {
        case "commit": _ = try scope.operation.commit(reviewed)
        case "undo": _ = try scope.operation.undo(reviewed.operationID)
        case "recover": try scope.operation.recover()
        case "interrupt":
            let failing = Engine(libraryID: library, root: scope.root, privateDirectory: scope.metadata, fault: {
                if $0 == .didPublish(0) { _exit(117) }
            })
            _ = try failing.commit(reviewed)
        default: throw Failure(description: "invalid child step")
        }
    }

    private static func samplePNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let context = try requireValue(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "PNG context")
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        let image = try requireValue(context.makeImage(), "PNG image")
        let buffer = NSMutableData()
        let destination = try requireValue(CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil),
                                           "PNG writer")
        CGImageDestinationAddImage(destination, image, nil)
        try expect(CGImageDestinationFinalize(destination), "encode synthetic PNG")
        return buffer as Data
    }
}
