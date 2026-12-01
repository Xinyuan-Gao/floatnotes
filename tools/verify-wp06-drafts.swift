import Darwin
import Foundation

@main
enum WP06DraftCheck {
    enum Failure: Error { case assertion(String) }

    static func require(_ condition: @autoclosure () throws -> Bool, _ context: String) throws {
        if try !condition() { throw Failure.assertion(context) }
    }

    static func expectFailure(_ work: () throws -> Void, _ context: String) throws {
        do { try work() } catch { return }
        throw Failure.assertion(context)
    }

    static func main() {
        do { try run() }
        catch {
            print("FAIL \(error)")
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("wp06-draft-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DraftLifecycleStore(directory: temp)
        let old = DraftLifecycleStore(directory: temp)
        let lib = UUID(), otherLib = UUID()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        let draft = DraftRecord(libraryID: lib, title: "待整理实验", body: "正文", now: epoch)
        let file = store.url(libraryID: lib, id: draft.id)
        try require(try store.entries(in: lib).isEmpty && !FileManager.default.fileExists(atPath: temp.path), "read before create")
        let create = try store.prepareCreate(draft)
        try require(create.before == nil && create.after != nil && create.url == file, "WAL draft create bytes")
        try require(!FileManager.default.fileExists(atPath: temp.path), "prepare creates no file")
        try store.commit(create)
        try require(try old.entries(in: lib) == [draft] && (try old.entries(in: otherLib)).isEmpty, "reopen and library isolation")
        var metadata = stat()
        try require(lstat(file.path, &metadata) == 0 && metadata.st_mode & 0o777 == 0o600, "private 0600")
        print("PASS scoped private draft creation and read-only WAL planning")

        let before7 = try store.planScan(libraryID: lib, now: epoch.addingTimeInterval(7 * day - 1), autoTrash: true) { _ in [] }
        try require(before7.mutations.isEmpty, "full seven days")
        let paused = try store.planScan(libraryID: lib, now: epoch.addingTimeInterval(61 * day), autoTrash: true) { _ in [.activeEditor] }
        try require(paused.mutations.isEmpty, "active draft protection")
        let wake = epoch.addingTimeInterval(61 * day)
        let wakePlan = try store.planScan(libraryID: lib, now: wake, autoTrash: true) { _ in [] }
        try require(wakePlan.mutations.count == 1 && wakePlan.mutations[0].afterRecord?.state == .pending, "wake cannot skip pending")
        let pending = try unwrap(wakePlan.mutations[0].afterRecord)
        try require(pending.stateEnteredAt == wake && pending.deadline == wake.addingTimeInterval(3 * day), "pending interval begins at actual transition")
        try require(try old.entries(in: lib).first?.state == .temporary, "planning is read-only")
        try store.commit(wakePlan.mutations[0])
        let earliest = try store.planScan(libraryID: lib, now: wake.addingTimeInterval(3 * day - 1), autoTrash: true) { _ in [] }
        try require(earliest.mutations.isEmpty, "first pending window is full 72h")
        print("PASS 7-day deadline, blocked active editor and wake one-transition rule")

        let autoDisabled = try store.planScan(libraryID: lib, now: wake.addingTimeInterval(8 * day), autoTrash: false) { _ in [] }
        let protected = try store.planScan(libraryID: lib, now: wake.addingTimeInterval(8 * day), autoTrash: true) { _ in [.inFlightOperation, .undoHistory] }
        try require(autoDisabled.mutations.isEmpty && protected.mutations.isEmpty, "disabled or protected pending keeps files")
        let trashDate = wake.addingTimeInterval(3 * day)
        let auto = try store.planScan(libraryID: lib, now: trashDate, autoTrash: true) { _ in [] }
        try require(auto.mutations.count == 1 && auto.mutations[0].afterRecord?.state == .trash, "72h explicit opt-in")
        let trashed = try unwrap(auto.mutations[0].afterRecord)
        try store.commit(auto.mutations[0])
        let pre30 = try store.planScan(libraryID: lib, now: trashDate.addingTimeInterval(30 * day - 1), autoTrash: true) { _ in [] }
        try require(pre30.cleanupEligible.isEmpty, "full 30 days required")
        let due = trashDate.addingTimeInterval(30 * day)
        let duePlan = try store.planScan(libraryID: lib, now: due, autoTrash: true) { _ in [] }
        try require(duePlan.cleanupEligible == [draft.id] && duePlan.mutations.isEmpty, "manual-only purge after 30d")
        let protectedDue = try store.planScan(libraryID: lib, now: due, autoTrash: true) { _ in [.formalNote, .recovery] }
        try require(protectedDue.cleanupEligible.isEmpty, "all protection prevents physical cleanup")
        print("PASS 72h opt-in soft delete and 30-day eligibility, reference protection")

        let noSecond = DraftLifecycle.authorizeCleanup(trashed, now: due, protection: [], firstConfirmed: true, secondConfirmed: false)
        let protectedPermit = DraftLifecycle.authorizeCleanup(trashed, now: due, protection: [.undoHistory], firstConfirmed: true, secondConfirmed: true)
        let approved = try unwrap(DraftLifecycle.authorizeCleanup(trashed, now: due, protection: [], firstConfirmed: true, secondConfirmed: true))
        try require(noSecond == nil && protectedPermit == nil, "two confirmations and current protection")
        try expectFailure({ _ = try store.prepare(id: trashed.id, libraryID: lib, expectedRevision: trashed.revision, command: .purge(approved), now: due, protection: [.undoHistory]) }, "protection rechecked before purge")
        let purge = try unwrap(store.prepare(id: trashed.id, libraryID: lib, expectedRevision: trashed.revision, command: .purge(approved), now: due))
        try require(purge.beforeRecord == trashed && purge.after == nil && FileManager.default.fileExists(atPath: file.path), "purge staged only")
        print("PASS separately confirmed purge, protected apply remains blocked")

        let restore = try unwrap(store.prepare(id: trashed.id, libraryID: lib, expectedRevision: trashed.revision, command: .restore, now: due))
        try require(restore.afterRecord?.state == .temporary && restore.afterRecord?.deadline == due.addingTimeInterval(7 * day), "restore resets interval")
        try store.commit(restore)
        try expectFailure({ try store.commit(purge) }, "stale purge cannot remove restored document")
        try expectFailure({ _ = try store.prepare(id: trashed.id, libraryID: lib, expectedRevision: trashed.revision, command: .keep, now: due) }, "revision guard")
        print("PASS restore and stale scan/purge rejection")

        let restored = try unwrap(restore.afterRecord)
        let opened = try old.snapshot(libraryID: lib, id: draft.id)
        try require(opened.record == restored, "preview doesn't update timing")
        let unchanged = try old.prepare(id: restored.id, libraryID: lib, expectedRevision: restored.revision, command: .save(restored.edit), now: due.addingTimeInterval(1))
        try require(unchanged == nil, "no-op save doesn't update timing")
        var revised = restored.edit
        revised.body = "已实质更新"
        let saved = try unwrap(old.prepare(id: restored.id, libraryID: lib, expectedRevision: restored.revision, command: .save(revised), now: due.addingTimeInterval(60)))
        try require(saved.afterRecord?.lastSubstantiveEditAt == due.addingTimeInterval(60), "substantive save refresh")
        try old.commit(saved)
        let savedRecord = try unwrap(saved.afterRecord)
        let later = due.addingTimeInterval(12 * day)
        let deferred = try unwrap(old.prepare(id: savedRecord.id, libraryID: lib, expectedRevision: savedRecord.revision, command: .postpone(until: later), now: due.addingTimeInterval(90)))
        try require(deferred.afterRecord?.lastSubstantiveEditAt == savedRecord.lastSubstantiveEditAt && deferred.afterRecord?.deadline == later, "explicit postponement extends only deadline")
        print("PASS preview/no-op reads don't refresh time; real edits and deferral do")

        // Decode an old record with no lifecycle state. Existing Markdown notes remain
        // outside automatic selection, while imported legacy records default to kept.
        let legacyID = UUID()
        let snapshot = try JSONSerialization.data(withJSONObject: [
            "id": legacyID.uuidString, "libraryID": lib.uuidString, "title": "旧摘录", "body": "原内容"
        ])
        try snapshot.write(to: old.url(libraryID: lib, id: legacyID))
        let legacy = try unwrap(old.entries(in: lib).first { $0.id == legacyID })
        try require(legacy.state == .kept && legacy.deadline == nil, "legacy default kept")
        let autoLegacy = try old.planScan(libraryID: lib, now: due.addingTimeInterval(90 * day), autoTrash: true) { _ in [] }
        try require(!autoLegacy.mutations.contains { $0.beforeRecord?.id == legacyID }, "legacy excluded")
        let explicit = try unwrap(old.prepare(id: legacy.id, libraryID: lib, expectedRevision: legacy.revision, command: .makeTemporary, now: due))
        try require(explicit.afterRecord?.deadline == due.addingTimeInterval(7 * day), "explicit change opts in with a full window")
        print("PASS migrated legacy record defaults to kept, explicit opt-in works")

        let assets = [
            DraftAsset(filename: "图一 draft.png", caption: "截图 A", figureNumber: 1),
            DraftAsset(filename: "raw.png", redactedFilename: "redacted.png", useRedacted: true, caption: "截图 B", figureNumber: 3)
        ]
        let source = DraftSource(appName: "浏览器", url: "https://example.invalid/article?a=1&b=2",
                                includeCapturedAt: true, includeApp: true, includeURL: true)
        let incoming = DraftRecord(libraryID: lib, title: "汇总", body: "保留文本\n![](file:///Users/private/Desktop/screen.png)",
                                   assets: assets, source: source, aiLabels: ["摘要"], isAIGenerated: true, now: epoch)
        let out = try DraftHandoff.markdown(incoming)
        try require(out.contains("attachments/%E5%9B%BE%E4%B8%80%20draft.png")
                    && out.contains("attachments/redacted.png") && !out.contains("attachments/raw.png")
                    && out.contains("图 3") && out.contains("AI 辅助生成") && out.contains("UTC")
                    && out.contains("https://example.invalid/article") && !out.contains("/Users/private"), "archive privacy and relative media")
        let handoffRefs = DraftAttachmentReferences.inMarkdown(out)
        try require(handoffRefs.isSuperset(of: ["图一 draft.png", "redacted.png"]), "encoded resource discovery")
        let canonical = DraftAttachmentReferences.inMarkdown(out + "\n示例路径 attachments/nonexistent.png", conservative: false)
        try require(canonical == ["图一 draft.png", "redacted.png"], "archive validates actual canonical destinations only")
        let privateSource = DraftSource(appName: "/Users/private/secret.app", url: "file:///Users/private/x",
                                       includeCapturedAt: false, includeApp: true, includeURL: true)
        let hidden = DraftRecord(libraryID: lib, title: "脱敏", body: "正文", source: privateSource, now: epoch)
        let safe = try DraftHandoff.markdown(hidden)
        try require(!safe.contains("/Users/private") && !safe.contains("采集时间"), "only permitted source metadata")
        print("PASS portable Markdown, confirmed provenance, redacted images and no local paths")

        let initial = try old.prepareCreate(incoming)
        try old.commit(initial)
        try require(try old.protectedReferences(libraryID: lib).isSuperset(of: ["图一 draft.png", "raw.png", "redacted.png"]), "both variants protected")
        var edit = incoming.edit
        edit.assets.removeFirst()
        let archived = try unwrap(old.prepare(id: incoming.id, libraryID: lib, expectedRevision: incoming.revision,
                                              command: .archive(DraftArchiveTarget(noteID: "课题", operationID: UUID()), edit: edit), now: due))
        try require(archived.beforeRecord == incoming && archived.afterRecord?.state == .archived
                    && archived.afterRecord?.archiveTarget?.noteID == "课题" && archived.afterRecord?.assets.count == 1,
                    "archive cross-file WAL records carry source/target state")
        try old.commit(archived)
        try require(try old.protectedReferences(libraryID: lib).contains("redacted.png"), "archive records protect assets")
        print("PASS archive state preimage and draft attachment reference collection")

        let literal = "![](attachments/a.png)\n![](<attachments/含 空格.png>)\n[image]: floatnotes://media/abc%2B123.png\n<img src=\"attachments/w.png\">"
        let refs = DraftAttachmentReferences.inMarkdown(literal)
        try require(refs.isSuperset(of: ["a.png", "含 空格.png", "abc+123.png", "w.png"]), "unified Markdown attachment references")
        try require(DraftAttachmentReferences.removingImages(in: literal, filenames: ["含 空格.png"]).contains("![](attachments/a.png)"), "strip selected image only")
        try expectFailure({
            _ = try DraftHandoff.markdown(.init(libraryID: lib, title: "输入", body: "", assets: [.init(filename: "../escape.png")], now: epoch))
        }, "attachment traversal blocked")
        print("PASS unified parser, image removal and attachment traversal refusal")

        let nested = "![](attachments/trial(2).png#preview)\n![cloud](floatnotes://media/relative.png)\n[private]: <file:///Users/private/clip.png>\n[old](~/private/cap.png)\n<img src=\"/Users/private/html.png\">"
        try require(DraftAttachmentReferences.inMarkdown(nested).contains("trial(2).png"), "balanced parentheses and URL fragment")
        let fileSafe = try DraftHandoff.markdown(.init(libraryID: lib, title: "可搬移", body: nested, now: epoch))
        try require(!fileSafe.contains("floatnotes://media/") && fileSafe.contains("attachments/relative.png"), "rewrite older media URLs")
        try require(!fileSafe.contains("/Users/private") && !fileSafe.contains("~/private"), "strip private inline/reference/HTML media")
        print("PASS nested destinations and private-media placeholders replace local paths")

        let foreignReferenceDraft = DraftRecord(libraryID: otherLib, title: "带图", body: "", assets: assets, now: epoch)
        try store.commit(store.prepareCreate(foreignReferenceDraft))
        let borrowedAttachment = try store.planScan(libraryID: otherLib, now: epoch.addingTimeInterval(7 * day), autoTrash: true) { _ in [.formalNote] }
        try require(borrowedAttachment.mutations.first?.afterRecord?.state == .pending, "shared assets must not block non-destructive pending")
        print("PASS shared formal attachment allows pending but protects automatic trash and physical cleanup")
    }

    static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure.assertion("missing expected value") }
        return value
    }
}
