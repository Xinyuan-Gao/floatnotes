import Darwin
import Foundation

private typealias Store = ReversibleOperationStore
private typealias Action = ReversibleOperation

private struct Fixture {
    let base: URL
    let root: URL
    let journal: URL
    let id: UUID

    init(base: URL, id: UUID = UUID()) throws {
        self.base = base
        root = base.appendingPathComponent("library", isDirectory: true)
        journal = base.appendingPathComponent("private", isDirectory: true)
        self.id = id
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func store(fault: ((Store.Checkpoint) throws -> Void)? = nil,
               preserveIdentity: Store.PreserveIdentity? = nil,
               noteIdentity: ((String) -> UUID?)? = nil) -> Store {
        Store(libraryID: id, root: root, privateDirectory: journal, fault: fault,
              preserveNoteIdentity: preserveIdentity, noteIdentity: noteIdentity)
    }

    func noteURL(_ id: String) -> URL { root.appendingPathComponent(id).appendingPathExtension("md") }

    func put(_ note: String, _ text: String) throws {
        try Data(text.utf8).write(to: noteURL(note), options: [])
    }

    func delta(_ target: Action.Target, _ text: String?) throws -> Action.Change {
        let reference = try store().snapshot(target)
        return .init(target: target, before: reference.data, after: text.map { Data($0.utf8) },
                     expectedVersion: reference.version)
    }

    func operation(_ kind: Action.Kind, _ changes: [Action.Change], id: UUID = UUID(),
                   references: Set<String> = []) -> Action {
        .init(operationID: id, libraryID: self.id, kind: kind, title: kind.rawValue,
              changes: changes, attachmentReferences: references)
    }

    func expect(_ target: Action.Target, _ text: String?, line: UInt = #line) throws {
        let actual = try store().snapshot(target).data
        require(actual == text.map { Data($0.utf8) }, "Expected \(target.name) to contain \(String(describing: text)); found \(String(describing: actual.flatMap { String(data: $0, encoding: .utf8) }))", line: line)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

private func require(_ condition: @autoclosure () -> Bool, _ desc: String, line: UInt = #line) {
    if !condition() {
        fputs("FAIL line \(line): \(desc)\n", stderr)
        exit(1)
    }
}

private func mustThrow(_ label: String, _ body: () throws -> Void) {
    do { try body() }
    catch { return }
    require(false, label)
}

private enum Fault: Error { case forced }

@main
enum WP06WALCheck {
    private static let archiveBefore = "# Today\n\n## Entry\n\n![photo](attachments/photo.png)\n"
    private static let archiveAfter = "# Today\n"
    private static let targetBefore = "# Topic\n"
    private static let targetAfter = "# Topic\n\n## Entry\n\n![photo](attachments/photo.png)\n"

    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 5 && arguments[1] == "--reopen-and-undo" {
            let f = try Fixture(base: URL(fileURLWithPath: arguments[2], isDirectory: true), id: UUID(uuidString: arguments[3])!)
            let operationID = UUID(uuidString: arguments[4])!
            let result = try f.store().undo(operationID)
            _exit(result.status == .undone ? 82 : 83)
        }
        if arguments.count == 4 && arguments[1] == "--competing-writer" {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
            let op = try JSONDecoder().decode(Action.self, from: bytes)
            let fixture = try Fixture(base: URL(fileURLWithPath: arguments[2], isDirectory: true), id: op.libraryID)
            do {
                _ = try fixture.store().commit(op)
                _exit(80)
            } catch Store.StoreError.fileChanged {
                _exit(81)
            }
        }
        if arguments.count == 7 && arguments[1] == "--child" {
            let fixture = try Fixture(base: URL(fileURLWithPath: arguments[2], isDirectory: true), id: UUID(uuidString: arguments[3])!)
            let operationID = UUID(uuidString: arguments[4])!
            let action = arguments[5]
            let stage = arguments[6]
            let engine = fixture.store(fault: { point in
                if checkpointName(point) == stage { _exit(73) }
            })
            if action == "commit" { _ = try engine.commit(archive(fixture, id: operationID)) }
            else { _ = try engine.undo(operationID) }
            _exit(74)
        }

        try testShapes()
        try testLocalizedUndo()
        try testManualAlreadyUndone()
        try testAmbiguityAndExternalOverwrite()
        try testCompareAndSwap()
        try testCrossLibraryAndReadOnly()
        try testInterruptedTransactions()
        try testCompetingProcesses()
        try testRecoveryReconcilesIdentity()
        try testRollbackOnMidFlightPermissionChange()
        try testKeepCurrentAfterConflict()
        try testReferencesAndClear()
        print("PASS WP06 WAL suite")
    }

    private static func fixture(_ suffix: String) throws -> Fixture {
        try Fixture(base: FileManager.default.temporaryDirectory
            .appendingPathComponent("floatnotes-wal-\(suffix)-\(UUID())", isDirectory: true))
    }

    private static func archive(_ f: Fixture, id: UUID = UUID()) throws -> Action {
        f.operation(.archive, [
            try f.delta(.note("topic"), targetAfter),
            try f.delta(.note("today"), archiveAfter),
            try f.delta(.state("draft-fixture.json"), #"{"status":"archived"}"#),
            try f.delta(.attachment("photo.png"), "synthetic-image"),
        ], id: id, references: ["photo.png"])
    }

    private static func seedArchive(_ f: Fixture) throws {
        try f.put("topic", targetBefore)
        try f.put("today", archiveBefore)
        let state = f.store().stateURL("draft-fixture.json")
        try FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(#"{"status":"pending"}"#.utf8).write(to: state)
    }

    private static func testShapes() throws {
        let f = try fixture("shapes")
        defer { f.remove() }
        try f.put("target", "# Start\n")
        for (kind, target, expected) in [
            (Action.Kind.insertAI, Action.Target.note("target"), "# Start\n\nAnswer\n"),
            (.replaceAI, .note("target"), "# Replacement\n"),
            (.createDraft, .state("draft-created.json"), #"{"status":"temporary","markdown":"AI draft"}"#),
            (.saveTeleprompter, .note("teleprompter"), "# AI notes\n"),
            (.trash, .note("target"), nil),
        ] {
            let before = try f.store().snapshot(target)
            let op = f.operation(kind, [try f.delta(target, expected)])
            let committed = try f.store().commit(op)
            require(committed.status == .committed, "commit records \(kind)")
            try f.expect(target, expected)
            let reopened = f.store()
            try reopened.recover()
            let duplicate = try reopened.commit(op)
            require(duplicate.status == .committed, "duplicate commit stays committed")
            let child = try startChild(["--reopen-and-undo", f.base.path, f.id.uuidString, op.operationID.uuidString])
            child.waitUntilExit()
            require(child.terminationStatus == 82, "new process can undo \(kind)")
            let actual = try f.store().snapshot(target).data
            require(actual == before.data, "byte compare after \(kind)")
            let repeated = try f.store().undo(op.operationID)
            let commitAfterUndo = try f.store().commit(op)
            require(repeated.status == .undone && commitAfterUndo.status == .undone, "repeat does not publish")
        }
        print("PASS insert, replacement, draft create, teleprompter save, trash: restart, undo, byte equality and duplicate IDs")
    }

    private static func testLocalizedUndo() throws {
        let f = try fixture("local")
        defer { f.remove() }
        let before = "# Head\n\nIntro\n\nKeep this\n\nFinal\n"
        let after = "# Head\n\nIntro\n\nAI answer\n\nKeep this\n\nFinal\n"
        try f.put("target", before)
        let op = f.operation(.insertAI, [try f.delta(.note("target"), after)])
        _ = try f.store().commit(op)
        try f.put("target", "# Head changed\n\nIntro edited\n\nAI answer\n\nKeep this\n\nFinal edited\n")
        _ = try f.store().undo(op.operationID)
        try f.expect(.note("target"), "# Head changed\n\nIntro edited\n\nKeep this\n\nFinal edited\n")
        let stable = UUID()
        let base = f.store(noteIdentity: { _ in stable })
        let additive = f.operation(.insertAI, [try f.delta(.note("target"), "# Head changed\n\nIntro edited\n\nAnswer by ID\n\nKeep this\n\nFinal edited\n")])
        _ = try base.commit(additive)
        try Data("# Head changed\n\nIntro edited\n\nAnswer by ID\n\nKeep this\n\nOther edit\n".utf8).write(to: f.noteURL("target"), options: .atomic)
        _ = try f.store(noteIdentity: { _ in stable }).undo(additive.operationID)
        try f.expect(.note("target"), "# Head changed\n\nIntro edited\n\nKeep this\n\nOther edit\n")
        print("PASS localized inverse preserves in-place and identity-verified atomic unrelated edits")
    }

    private static func testManualAlreadyUndone() throws {
        let f = try fixture("manual")
        defer { f.remove() }
        let before = "# Target\n\nNearby\n\nFinal\n"
        let after = "# Target\n\nAnswer\n\nNearby\n\nFinal\n"
        try f.put("target", before)
        let op = f.operation(.insertAI, [try f.delta(.note("target"), after)])
        _ = try f.store().commit(op)
        let manual = before + "\nHand edit\n"
        try f.put("target", manual)
        let physical = try f.store().snapshot(.note("target"))
        _ = try f.store().undo(op.operationID)
        let unchanged = try f.store().snapshot(.note("target"))
        require(physical == unchanged, "cross-editor Undo does not remove a second block or rewrite note")
        print("PASS already-undone block marks operation without touching unrelated content or file identity")
    }

    private static func testAmbiguityAndExternalOverwrite() throws {
        let f = try fixture("conflict")
        defer { f.remove() }
        try f.put("target", "# Target\n\nBefore\n\nAfter\n")
        let op = f.operation(.replaceAI, [try f.delta(.note("target"), "# Target\n\nAI block\n\nAfter\n")])
        _ = try f.store().commit(op)
        let userText = "# Target\n\nAI block edited by hand\n\nAfter\n"
        try f.put("target", userText)
        mustThrow("edited AI block should not be reverted") { _ = try f.store().undo(op.operationID) }
        try f.expect(.note("target"), userText)
        let data = try f.store().recoveryCopies(for: op.operationID)
        require(data.count == 1 && data[0].current == Data(userText.utf8), "conflict copy carries both versions")

        let knownAfter = "# Target\n\nAI block\n\nAfter\n"
        let replacement = f.base.appendingPathComponent("replacement")
        try Data(knownAfter.utf8).write(to: replacement)
        require(rename(replacement.path, f.noteURL("target").path) == 0, "atomic same-name replacement")
        mustThrow("same-name exact bytes with foreign inode should not be reverted") { _ = try f.store().undo(op.operationID) }
        try f.expect(.note("target"), knownAfter)

        let pending = f.operation(.replaceAI, [try f.delta(.note("target"), "New content")])
        try f.put("target", "External")
        mustThrow("stale reviewed write cannot publish") { _ = try f.store().commit(pending) }
        try f.expect(.note("target"), "External")
        let copies = try f.store().recoveryCopies(for: pending.operationID)
        require(copies[0].original == Data(knownAfter.utf8) && copies[0].proposed == Data("New content".utf8),
                "preflight conflict keeps recovery state")
        print("PASS modified-block and physical same-name conflicts never overwrite current content, recovery copy available")
    }

    private static func testCompareAndSwap() throws {
        let f = try fixture("cas")
        defer { f.remove() }
        try f.put("target", "original")
        let url = f.noteURL("target")
        let original = try Store.snapshot(at: url)
        let competitor = f.base.appendingPathComponent("external")
        try Data("original".utf8).write(to: competitor)
        require(rename(competitor.path, url.path) == 0, "reuse same pathname externally")
        mustThrow("physical CAS version from review") {
            try Store.publish(data: Data("mine".utf8), to: url, expecting: original)
        }
        try f.expect(.note("target"), "original")

        let reviewed = try Store.snapshot(at: url)
        mustThrow("CAS rechecks after entering the identity wrapper") {
            try Store.publish(data: Data("mine".utf8), to: url, expecting: reviewed) { _, _, action in
                try f.put("target", "external during wrapper")
                try action()
            }
        }
        try f.expect(.note("target"), "external during wrapper")
        let next = try Store.snapshot(at: url)
        try Store.publish(data: Data("now reviewed".utf8), to: url, expecting: next)
        try f.expect(.note("target"), "now reviewed")
        print("PASS debounced writer CAS detects exact same-name inode replacement and an external write at publication")
    }

    private static func testCrossLibraryAndReadOnly() throws {
        let f = try fixture("scope")
        let foreign = try fixture("foreign")
        defer { f.remove(); foreign.remove() }
        try f.put("target", "old")
        try foreign.put("target", "foreign")
        let op = f.operation(.replaceAI, [try f.delta(.note("target"), "mine")])
        let wrongScope = Store(libraryID: f.id, root: foreign.root, privateDirectory: f.journal)
        _ = try f.store().commit(op)
        mustThrow("wrong identifier") { _ = try foreign.store().commit(op) }
        mustThrow("same UUID with mismatched physical root") { _ = try wrongScope.undo(op.operationID) }
        try foreign.expect(.note("target"), "foreign")

        let readonly = f.noteURL("target")
        require(chmod(readonly.path, 0o400) == 0, "make fixture note read-only")
        mustThrow("read-only undo leaves bytes") { _ = try f.store().undo(op.operationID) }
        try f.expect(.note("target"), "mine")
        require(chmod(readonly.path, 0o600) == 0, "restore fixture permissions")
        _ = try f.store().undo(op.operationID)

        let targetOutside = foreign.noteURL("target")
        require(symlink(targetOutside.path, f.noteURL("symlink").path) == 0, "create fixture symlink")
        mustThrow("refuse external link") { _ = try f.store().snapshot(.note("symlink")) }
        try foreign.expect(.note("target"), "foreign")
        print("PASS library and symlink isolation, read-only undo pauses and can retry")
    }

    private static func testInterruptedTransactions() throws {
        let phases: [Store.Checkpoint] = [.journalPrepared]
            + (0..<4).map(Store.Checkpoint.stagePrepared)
            + [.allStagesPrepared]
            + (0..<4).flatMap { [.willPublish($0), .didPublish($0)] }
            + [.willMarkTerminal, .terminalMarked]
        var exits = 0
        for phase in phases {
            let f = try fixture("crash")
            defer { f.remove() }
            try seedArchive(f)
            let opID = UUID()
            let op = try archive(f, id: opID)
            try runChild(f, id: opID, action: "commit", at: phase)
            exits += 1
            try f.store().recover()
            try f.expect(.note("today"), archiveAfter)
            try f.expect(.note("topic"), targetAfter)
            try f.expect(.attachment("photo.png"), "synthetic-image")
            try f.expect(.state("draft-fixture.json"), #"{"status":"archived"}"#)
            let replayed = try f.store().commit(op)
            require(replayed.status == .committed, "committed replay is idempotent")
            _ = try f.store().undo(opID)
            try f.expect(.note("today"), archiveBefore)
            try f.expect(.note("topic"), targetBefore)
            try f.expect(.state("draft-fixture.json"), #"{"status":"pending"}"#)
            try f.expect(.attachment("photo.png"), "synthetic-image")
        }
        for phase in phases where phase != .stagePrepared(3) && phase != .willPublish(3) && phase != .didPublish(3) {
            let f = try fixture("undo-crash")
            defer { f.remove() }
            try seedArchive(f)
            let op = try archive(f)
            _ = try f.store().commit(op)
            try runChild(f, id: op.operationID, action: "undo", at: phase)
            exits += 1
            try f.store().recover()
            try f.expect(.note("today"), archiveBefore)
            try f.expect(.note("topic"), targetBefore)
            try f.expect(.state("draft-fixture.json"), #"{"status":"pending"}"#)
            try f.expect(.attachment("photo.png"), "synthetic-image")
            let repeated = try f.store().undo(op.operationID)
            require(repeated.status == .undone, "undone replay is idempotent")
        }
        print("PASS \(exits) actual child-process interruptions through archive stages, publications, terminal and undo")
    }

    private static func testCompetingProcesses() throws {
        let f = try fixture("race")
        defer { f.remove() }
        try f.put("target", "base")
        let inputs = [
            f.operation(.replaceAI, [try f.delta(.note("target"), "first")]),
            f.operation(.replaceAI, [try f.delta(.note("target"), "second")]),
        ]
        var children: [Process] = []
        for (index, input) in inputs.enumerated() {
            let request = f.base.appendingPathComponent("request-\(index)")
            try JSONEncoder().encode(input).write(to: request)
            try children.append(startChild(["--competing-writer", f.base.path, request.path]))
        }
        for process in children { process.waitUntilExit() }
        require(children.map(\.terminationStatus).sorted() == [80, 81], "locked process pair commits one reviewed baseline")
        let winner = children[0].terminationStatus == 80 ? 0 : 1
        try f.expect(.note("target"), winner == 0 ? "first" : "second")
        let history = try f.store().history()
        require(history.filter { $0.status == .committed }.count == 1, "only one process produced a committed edit")
        _ = try f.store().undo(inputs[winner].operationID)
        try f.expect(.note("target"), "base")
        print("PASS simultaneous subprocesses on one baseline serialize one commit and one explicit conflict")
    }

    private static func testRecoveryReconcilesIdentity() throws {
        let f = try fixture("identity")
        defer { f.remove() }
        try f.put("target", "old identity")
        let oldVersion = try f.store().snapshot(.note("target")).version
        let stable = UUID()
        let op = f.operation(.insertAI, [try f.delta(.note("target"), "new identity")])
        let interrupted = f.store(preserveIdentity: { _, _, publish in
            try publish()
            throw Store.StoreError.interrupted(.didPublish(0))
        })
        mustThrow("stop inside identity handoff after bytes are published") { _ = try interrupted.commit(op) }
        try f.expect(.note("target"), "new identity")
        var repaired = false
        let reopened = Store(libraryID: f.id, root: f.root, privateDirectory: f.journal,
                             noteIdentity: { _ in repaired ? stable : nil },
                             reconcilePublishedNote: { installed, displaced in
            let stage = try Store.snapshot(at: displaced)
            let live = try Store.snapshot(at: installed)
            require(stage.version == oldVersion && live.data == Data("new identity".utf8),
                    "reconciliation only sees verified displaced old version and actual new note")
            repaired = true
        })
        try reopened.recover()
        require(repaired, "restart reconciled identity before commit timestamp")
        let inPlaceNewFile = f.base.appendingPathComponent("owned replacement")
        try Data("new identity".utf8).write(to: inPlaceNewFile)
        require(rename(inPlaceNewFile.path, f.noteURL("target").path) == 0, "install fixture owned replacement")
        _ = try f.store(noteIdentity: { _ in stable }).undo(op.operationID)
        try f.expect(.note("target"), "old identity")
        print("PASS published-but-unbound note calls verified identity handoff on recovery, retains logical Undo")
    }

    private static func testRollbackOnMidFlightPermissionChange() throws {
        let f = try fixture("rollback")
        defer { f.remove() }
        try seedArchive(f)
        let op = try archive(f)
        let current = f.noteURL("today")
        let engine = f.store(fault: { point in
            if point == .didPublish(1) {
                require(chmod(current.path, 0o400) == 0, "mid-flight permission fixture")
            }
        })
        mustThrow("mid-flight failure annotates rollback") { _ = try engine.commit(op) }
        try f.expect(.note("topic"), targetBefore)
        try f.expect(.note("today"), archiveBefore)
        try f.expect(.state("draft-fixture.json"), #"{"status":"pending"}"#)
        try f.expect(.attachment("photo.png"), nil)
        let history = try f.store().history()
        require(history.count == 1 && history[0].status == .rolledBack, "technical failure rolls back matching prior steps")
        print("PASS mid-archive permission change restores prior target and attachment; source and draft remain")
    }

    private static func testKeepCurrentAfterConflict() throws {
        let f = try fixture("resolve")
        defer { f.remove() }
        try seedArchive(f)
        let op = try archive(f)
        let current = f.noteURL("today")
        let outsideStage = "actual displaced words ![x](attachments/displaced.png)"
        let outsideNow = "current external content"
        let engine = f.store(fault: { point in
            if point == .didPublish(1) {
                let stages = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil)
                guard let heldOtherVersion = stages.first(where: { $0.lastPathComponent.hasSuffix("-forward-1.tmp") })
                else { throw Fault.forced }
                try Data(outsideStage.utf8).write(to: heldOtherVersion)
                try f.put("topic", outsideNow)
                require(chmod(current.path, 0o400) == 0, "mid-flight conflict fixture")
            }
        })
        mustThrow("mid-flight blocked rollback") { _ = try engine.commit(op) }
        let reopened = f.store()
        mustThrow("app restart declines to overwrite conflicting current version") { try reopened.recover() }
        try f.expect(.note("topic"), outsideNow)
        try f.expect(.note("today"), archiveBefore)
        try f.expect(.state("draft-fixture.json"), #"{"status":"pending"}"#)
        let snapshot = try reopened.snapshot(.note("topic"))
        let initialCopy = try reopened.recoveryCopies(for: op.operationID).first(where: { $0.target == .note("topic") })
        require(initialCopy?.displaced == Data(outsideStage.utf8), "unresolved journal exposes displaced data")
        let resolved = try reopened.keepCurrentAfterConflict(op.operationID)
        require(resolved.status == .resolved, "confirmed keep-terminal record")
        try f.store().recover()
        let live = try f.store().snapshot(.note("topic"))
        require(live == snapshot, "resolution never writes the external destination")
        let keptCopy = try f.store().recoveryCopies(for: op.operationID).first(where: { $0.target == .note("topic") })
        require(keptCopy?.displaced == Data(outsideStage.utf8), "private resolved WAL retains actual displaced bytes")
        let references = try f.store().protectedAttachmentNames()
        require(references.contains("displaced.png"), "unrelated displaced attachment reference protected")
        let retry = try f.store().keepCurrentAfterConflict(op.operationID)
        require(retry.status == .resolved, "explicit resolution is idempotent")
        let fresh = f.operation(.insertAI, [try f.delta(.note("topic"), outsideNow + " then approved")])
        _ = try f.store().commit(fresh)
        try f.expect(.note("topic"), outsideNow + " then approved")
        print("PASS explicit conflict resolution keeps current files byte-identical, stores displaced version and unblocks future writes")
    }

    private static func testReferencesAndClear() throws {
        let f = try fixture("gc")
        defer { f.remove() }
        try f.put("target", "![x](attachments/old%20photo.png)\n")
        let op = f.operation(.replaceAI, [try f.delta(.note("target"), "![x](attachments/new.png)\n")],
                             references: ["snapshot.png"])
        let halted = f.store(fault: { if $0 == .journalPrepared { throw Fault.forced } })
        mustThrow("prepare fault") { _ = try halted.commit(op) }
        let pending = try f.store().protectedAttachmentNames()
        require(pending.isSuperset(of: ["old photo.png", "new.png", "snapshot.png"]), "pending WAL protects before and after refs")
        mustThrow("cannot clear uncompleted logs") { try f.store().clearCommittedHistory() }
        try f.store().recover()
        let saved = try f.store().protectedAttachmentNames()
        require(saved == pending, "committed Undo still protects refs")
        _ = try f.store().undo(op.operationID)
        let undone = try f.store().protectedAttachmentNames()
        require(undone == pending, "undone history still holds refs until clear")
        let journal = f.journal.appendingPathComponent(f.id.uuidString).appendingPathComponent("journal")
        let file = journal.appendingPathComponent(op.operationID.uuidString).appendingPathExtension("json")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        require(permissions?.intValue == 0o600, "WAL file permission 0600")
        try f.store().clearCommittedHistory()
        let cleared = try f.store().history()
        let references = try f.store().protectedAttachmentNames()
        require(cleared.isEmpty && references.isEmpty, "clear removes only terminal payloads/reference protection")
        let retry = try f.store().commit(op)
        require(retry.status == .undone, "ID tombstone still prevents replay after clearing Undo")
        mustThrow("undo cleared bytes") { _ = try f.store().undo(op.operationID) }
        print("PASS WAL/Undo references protected through explicit confirmed clear, 0600 history and idempotency tombstones")
    }

    private static func runChild(_ f: Fixture, id: UUID, action: String, at phase: Store.Checkpoint) throws {
        let process = try startChild(["--child", f.base.path, f.id.uuidString, id.uuidString, action, checkpointName(phase)])
        process.waitUntilExit()
        require(process.terminationStatus == 73, "kill checkpoint \(action)/\(checkpointName(phase)), exit \(process.terminationStatus)")
    }

    private static func startChild(_ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = arguments
        try process.run()
        return process
    }

    private static func checkpointName(_ point: Store.Checkpoint) -> String {
        switch point {
        case .journalPrepared: return "prepare"
        case .stagePrepared(let n): return "stage\(n)"
        case .allStagesPrepared: return "allStages"
        case .willPublish(let n): return "will\(n)"
        case .didPublish(let n): return "did\(n)"
        case .willMarkTerminal: return "willTerminal"
        case .terminalMarked: return "terminal"
        }
    }
}
