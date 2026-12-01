// Compiled only in the isolated application copy prepared by tools/wp07/prepare.py.
import AppKit

@MainActor
enum WP10TodoStage {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func run() async throws {
        let edges = EdgeTabs.shared
        let notes = NoteStore.shared
        let manager = NoteWindowManager.shared
        let id = try notes.createEmptyNote(named: "WP10 Isolated Task List")
        let head = "# Tasks\n\n" + String(repeating: "isolated fixture line\n", count: 500)
        let tasks = "\n- [x] one\n- [X] two\n+ [x] three\n- [ ] four\n* [ ] five\n"
        let three = TodoProgress(completed: 3, total: 5)
        let five = TodoProgress(completed: 5, total: 5)
        try require(notes.replaceAll(id, with: head), "write an isolated fixture")
        guard let identity = notes.appearanceIdentity(for: id),
              let item = edges.optionsFor(identity, at: NSEvent.mouseLocation, title: id) else {
            throw Failure(message: "need an isolated note identity and a safe display")
        }
        edges.updateItem(item)
        try await wait("initial ear") { edges.wp09Ear(item)?.window?.isVisible == true }
        try await wait("initial summary loaded") { edges.wp10HasNoteSummary(item) }
        // Capture the settled frame after the existing layout reapplies fractional
        // geometry to a panel AppKit may round on its first orderFront.
        edges.refresh()
        guard let ear = edges.wp09Ear(item) else { throw Failure(message: "missing actual edge view") }
        let idleEarLabel = ear.accessibilityLabel()
        try require(edges.wp10Progress(item) == nil && idleEarLabel == id, "notes without tasks have no progress")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let key = NSApp.keyWindow?.windowNumber
        // Drive the real Peek state machine with deterministic pointer samples.
        edges.wp10PausePointerSampling()
        try require(edges.wp08Hover(item), "open a real passive summary window")
        guard let peek = edges.wp10Summary else { throw Failure(message: "summary view missing") }
        let idlePeekLabel = peek.accessibilityLabel()
        try require(edges.wp07Probe(identity).previewLightweight && manager.editor(for: id) == nil,
                    "Peek remains non-key and pass-through, with no mounted editor")
        try await wait("settled Peek ear geometry before measuring count redraw") { !edges.wp11RailIsAnimating }
        let originalFrame = ear.window?.frame

        try require(notes.replaceAll(id, with: head + tasks), "persist three tasks beyond the 8 KiB summary")
        try await wait("didChange refresh to three") { edges.wp10Progress(item) == three && peek.todoProgress == three }
        try require(edges.wp09Ear(item) === ear && edges.wp10Summary === peek,
                    "progress redraw keeps the original ear and summary windows")
        try require(ear.window?.frame == originalFrame,
                    "progress redraw keeps the hit rectangle (\(String(describing: originalFrame)) → \(String(describing: ear.window?.frame)))")
        try require(ear.accessibilityLabel() == three.accessibilityLabel(for: id) &&
                    peek.accessibilityLabel() == three.accessibilityLabel(for: idlePeekLabel ?? ""),
                    "actual ear and Peek include the updated VoiceOver label")

        try require(notes.replaceAll(id, with: head + tasks.replacingOccurrences(of: "[ ]", with: "[x]")),
                    "mark all five tasks complete")
        try await wait("didChange refresh to five") { edges.wp10Progress(item) == five && peek.todoProgress == five }
        try require(ear.accessibilityLabel() == five.accessibilityLabel(for: id), "actual ear announces all five done")
        try require(notes.replaceAll(id, with: head + "<!--\n" + tasks + "-->\n"), "hide tasks inside an HTML comment")
        try await wait("didChange clears empty progress") { edges.wp10Progress(item) == nil && peek.todoProgress == nil }
        try require(ear.accessibilityLabel() == idleEarLabel && peek.accessibilityLabel() == idlePeekLabel,
                    "zero-task transitions remove both accessibility counts")
        try require(notes.replaceAll(id, with: head + tasks), "restore synthetic tasks for protection test")
        try await wait("didChange repopulates progress") { edges.wp10Progress(item) == three && peek.todoProgress == three }
        try require(manager.editor(for: id) == nil && NSApp.keyWindow?.windowNumber == key &&
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                    "all counts refreshed without activating the app or mounting a hidden editor")

        edges.refresh()
        TeleprompterCoordinator.shared.emergencyHide()
        try require(!MeetingPrivacyShield.allowsSensitivePresentation && edges.wp10Progress(item) == nil &&
                    edges.wp10Summary == nil && edges.wp09Ear(item) == nil && ear.window?.isVisible != true &&
                    peek.window?.isVisible != true, "protection clears caches and retracts both surfaces synchronously")
        try require(ear.accessibilityLabel() == idleEarLabel && peek.accessibilityLabel() == idlePeekLabel &&
                    peek.todoProgress == nil, "retained views also lose the accessible count")
        try await Task.sleep(for: .milliseconds(350))
        try require(edges.wp10Progress(item) == nil && edges.wp10Summary == nil && edges.wp09Ear(item) == nil,
                    "queued background read or didChange cannot repopulate progress in protection")
        TeleprompterCoordinator.shared.endSession()
        try await wait("explicit end permits fresh read") { edges.wp10Progress(item) == three }
        try require(edges.wp10Summary == nil && edges.wp09Ear(item) !== ear, "resume recreates only a resting ear")
        print("WP10 native PASS · file-backed 0 → 3/5 → 5/5 → 0 · zero hidden editors and focus changes · AX and stale scans cleared in protection")
    }

    private static func require(_ predicate: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try predicate() else { throw Failure(message: message) }
        print("PASS \(message)")
    }

    private static func wait(_ message: String, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw Failure(message: message) }
            try await Task.sleep(for: .milliseconds(15))
        }
        print("PASS \(message)")
    }
}
