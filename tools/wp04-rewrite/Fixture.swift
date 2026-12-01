import AppKit
import Foundation

@MainActor
enum WP04RewriteFixture {
    enum Failure: Error { case assertion(String), unsafeScope }

    static func launch() {
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                fputs("WP04 rewrite failed: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    static func scope() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["WP04_REWRITE_ROOT"], let domain = env["WP04_REWRITE_BUNDLE"],
              URL(fileURLWithPath: path).lastPathComponent.hasPrefix("wp04-rewrite."),
              domain.hasPrefix("com.xuanpage.wp04.rewrite."), Bundle.main.bundleIdentifier == domain,
              env["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"] == path + "/notes",
              env["FLOATNOTES_APPEARANCE_DIRECTORY"] == path + "/appearance",
              env["FLOATNOTES_EDGE_TABS_DIRECTORY"] == path + "/edges",
              env["FLOATNOTES_REVERSIBLE_DIRECTORY"] == path + "/operations",
              env["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"] == path + "/credentials.json" else { throw Failure.unsafeScope }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func run() async throws {
        let root = try scope()
        let notes = NoteStore.shared
        try require(notes.root.resolvingSymlinksInPath() == root.appendingPathComponent("notes").resolvingSymlinksInPath(),
                    "isolated note directory")
        guard let library = notes.appearanceLibraryID(create: true) else { throw Failure.unsafeScope }
        let note = "Synthetic target"
        let original = Data("# Fixture\r\n\r\nReference paragraph.\r\n".utf8)
        let onDisk = notes.url(for: note)
        let store = try LibraryOperations.shared.ready(expectedLibraryID: library)
        if CommandLine.arguments.contains("--wp04-rewrite-undo") {
            let all = try store.history()
            let history = all.filter { $0.status == .committed }
            try require(history.count == 2 && all.count == 3 && all.allSatisfy { $0.operation.kind == .saveTeleprompter },
                        "two durable teleprompter saves and in-window undone entry")
            try require(try LibraryOperations.shared.drafts.entries(in: library).count == 1, "draft survived restart")
            for entry in history {
                try require(try store.undo(entry.operationID).status == .undone, "cross-process undo")
                try require(try store.undo(entry.operationID).status == .undone, "idempotent undo")
            }
            try require(try Data(contentsOf: onDisk) == original, "restored exact source bytes, CRLF included")
            try require(try LibraryOperations.shared.drafts.entries(in: library).isEmpty, "restored prior absence of draft")
            print("PASS distinct process undid both teleprompter WAL entries, restored exact Markdown bytes and draft state")
            return
        }
        let env = ProcessInfo.processInfo.environment
        guard let port = env["WP04_REWRITE_PORT"], UInt16(port) != nil else { throw Failure.unsafeScope }
        Settings.shared.aiEnabled = true
        Settings.shared.aiBaseURL = "http://127.0.0.1:\(port)/v1"
        Settings.shared.aiModelName = "wp04-synthetic"
        try original.write(to: onDisk)
        guard let identity = notes.appearanceIdentity(for: note) else { throw Failure.assertion("note identity") }
        let base = try notes.aiSnapshot(note)
        let input = "Selected synthetic source."
        var allowed = true
        let model = TeleprompterPreparationModel(source: .init(text: input, libraryID: library, note: identity,
                                                               noteVersion: base)) { allowed }
        try require(TeleprompterCards.split("one\ncontinued\n\ntwo\n", by: .paragraphs) == ["one\ncontinued", "two"],
                    "paragraph split")
        try require(TeleprompterCards.split("one\r\ntwo\n---\nthree", by: .shortCards) == ["one", "two", "three"],
                    "short cards and mixed newlines")
        try require(count(in: root) == 0, "opening sends nothing")
        model.stageRewrite()
        guard let first = model.outbound else { throw Failure.assertion("preview") }
        try await quiet(0, in: root)
        model.cancelRewrite()
        model.approveRewrite(first.id)
        try await quiet(0, in: root)

        model.stageRewrite()
        guard let expired = model.outbound else { throw Failure.assertion("expired preview") }
        try Data("External substitution".utf8).write(to: onDisk)
        model.approveRewrite(expired.id)
        try await quiet(0, in: root)
        try original.write(to: onDisk)
        model.protect()
        model.stageRewrite()
        try require(model.outbound == nil && model.text.isEmpty, "protection clears and refuses stage")
        print("PASS open, cancel, obsolete source, and protected model make zero network calls")

        let inProgress = "Debouncing source"
        let inProgressURL = notes.url(for: inProgress)
        try original.write(to: inProgressURL)
        guard let inProgressIdentity = notes.appearanceIdentity(for: inProgress) else {
            throw Failure.assertion("debouncing identity")
        }
        let pending = "# New synthetic edit\n"
        let inProgressModel = TeleprompterPreparationModel(source: .init(text: pending,
            libraryID: library, note: inProgressIdentity, noteVersion: try notes.aiSnapshot(inProgress),
            acceptedPendingDiskBytes: Data(NoteStore.toDiskForm(pending).utf8))) { allowed }
        _ = notes.loadForEditor(inProgress)
        notes.scheduleSave(inProgress, markdown: pending)
        try require(notes.flushPendingWrite(for: inProgress), "ordinary debounce CAS publishes captured pending data")
        inProgressModel.stageRewrite()
        try require(inProgressModel.outbound != nil, "captured debounce publication keeps source valid")
        inProgressModel.cancelRewrite()
        try Data("External drift following debounce".utf8).write(to: inProgressURL)
        inProgressModel.stageRewrite()
        try require(inProgressModel.outbound == nil, "different later external content remains stale")
        try await quiet(0, in: root)
        print("PASS exact captured debounce may land before AI review, later external drift is rejected")

        let fresh = TeleprompterPreparationModel(source: .init(text: input, libraryID: library, note: identity,
                                                               noteVersion: try notes.aiSnapshot(note))) { allowed }
        fresh.stageRewrite()
        guard let outbound = fresh.outbound else { throw Failure.assertion("current preview") }
        fresh.approveRewrite(outbound.id)
        fresh.approveRewrite(outbound.id)
        try await until("note rewrite result") { fresh.response != nil }
        try await quiet(1, in: root)
        try require(try Data(contentsOf: root.appendingPathComponent("request-1.json")) == outbound.body,
                    "review matches raw wire")
        try require(outbound.messages.filter { $0.role == "user" }.map(\.text) == [input], "only prepared input is sent")
        try require(try store.history().isEmpty, "result alone writes nothing")
        fresh.reviewNote(note)
        guard let cancelled = fresh.saveReview else { throw Failure.assertion("note review") }
        fresh.cancelSave()
        fresh.confirmSave(cancelled.id)
        try require(try Data(contentsOf: onDisk) == original, "cancel write leaves source untouched")
        let other = "Concurrent target"
        let otherURL = notes.url(for: other)
        try Data("# Other\n".utf8).write(to: otherURL)
        fresh.reviewNote(other)
        guard let concurrent = fresh.saveReview else { throw Failure.assertion("concurrent target review") }
        let concurrentEdit = Data("# External edit\n".utf8)
        try concurrentEdit.write(to: otherURL)
        fresh.confirmSave(concurrent.id)
        try await until("changed target rejected") { !fresh.saving }
        try require(try Data(contentsOf: otherURL) == concurrentEdit && store.history().isEmpty, "changed target stays exact")
        fresh.reviewNote(note)
        guard let save = fresh.saveReview else { throw Failure.assertion("note re-review") }
        fresh.confirmSave(save.id)
        try await until("note commit") { (try? store.history().count) == 1 }
        let changed = try Data(contentsOf: onDisk)
        try require(changed.starts(with: original) && changed != original, "append retains exact original prefix")

        let draft = TeleprompterPreparationModel(source: .init(text: "Second synthetic source.", libraryID: library)) { allowed }
        draft.stageRewrite()
        guard let second = draft.outbound else { throw Failure.assertion("draft preview") }
        draft.approveRewrite(second.id)
        try await until("draft rewrite result") { draft.response != nil }
        try await quiet(2, in: root)
        try require(try Data(contentsOf: root.appendingPathComponent("request-2.json")) == second.body, "draft wire matches review")
        draft.reviewDraft()
        guard let blocked = draft.saveReview else { throw Failure.assertion("draft save preview") }
        allowed = false
        draft.confirmSave(blocked.id)
        try require(try store.history().count == 1, "revoked permission refuses save")
        try require(try LibraryOperations.shared.drafts.entries(in: library).isEmpty, "revoked permission leaves draft absent")
        allowed = true
        draft.reviewDraft()
        guard let create = draft.saveReview else { throw Failure.assertion("draft re-review") }
        draft.confirmSave(create.id)
        try require(try store.history().count == 2, "draft WAL persisted")
        try require(try LibraryOperations.shared.drafts.entries(in: library).first?.body == draft.response,
                    "draft contains only confirmed result")
        print("PASS approved requests match exact wire bytes, stale/duplicate/cancelled controls do not write, explicit note and draft saves use WP06")
        try require(draft.canUndoSave, "visible inline undo is ready")
        draft.undoLastSave()
        try await until("inline undo") { !draft.saving }
        try require(try LibraryOperations.shared.drafts.entries(in: library).isEmpty && !draft.canUndoSave,
                    "in-window undo removes the saved draft and clears the action")
        draft.reviewDraft()
        guard let preserve = draft.saveReview else { throw Failure.assertion("draft review after inline undo") }
        draft.confirmSave(preserve.id)
        try require(try store.history().filter { $0.status == .committed }.count == 2, "fresh draft committed for next process")
        print("PASS inline undo uses the shared operation ID and removes the saved draft")

        let late = TeleprompterPreparationModel(source: .init(text: "Late synthetic source.", libraryID: library)) { allowed }
        late.stageRewrite()
        guard let cancelledResponse = late.outbound else { throw Failure.assertion("cancelled response preview") }
        late.approveRewrite(cancelledResponse.id)
        try await until("third request reached loopback") { count(in: root) == 3 }
        allowed = false
        late.protect()
        try await Task.sleep(for: .milliseconds(700))
        try require(late.response == nil && late.outbound == nil && late.saveReview == nil, "late reply is discarded")
        try require(try store.history().count == 3, "late reply cannot create writes")
        print("PASS late confirmed response is discarded after protection, with no extra write")
    }

    static func require(_ check: @autoclosure () throws -> Bool, _ name: String) throws {
        if try !check() { throw Failure.assertion(name) }
    }

    static func count(in root: URL) -> Int {
        (try? String(contentsOf: root.appendingPathComponent("request-count"), encoding: .utf8)).flatMap(Int.init) ?? 0
    }

    static func quiet(_ expected: Int, in root: URL) async throws {
        try await Task.sleep(for: .milliseconds(100))
        try require(count(in: root) == expected, "expected \(expected) loopback requests")
    }

    static func until(_ name: String, _ condition: () -> Bool) async throws {
        for _ in 0..<90 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw Failure.assertion("timed out: \(name)")
    }
}
