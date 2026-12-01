// Linked only into the scoped test application by prepare.py.
import AppKit

@MainActor
final class WP09DraggingInfo: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggedImageLocation: NSPoint { .zero }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(view: NSView, pasteboard: NSPasteboard) {
        draggingDestinationWindow = view.window
        draggingLocation = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        draggingPasteboard = pasteboard
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@MainActor
enum WP09DropStage {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct Receipt: Codable {
        let library: UUID
        let note: UUID
        let aiDraft: UUID
        let aiNote: UUID
        let attachments: [String]
    }

    private struct Storage: Equatable {
        let files: [String: Data]
        let counters: WP07EdgeCounters.Snapshot
    }

    private static let noteID = "WP09 target"
    private static let conflictID = "WP09 external conflict"
    private static let dirtyID = "WP09 dirty note"
    private static let original = Data("# WP09 fixture\r\n\r\nOriginal Markdown.\r\n".utf8)
    private static let external = Data("# Another program\r\n\r\nExternal version.\r\n".utf8)

    static func run(root: URL) async throws {
        guard let port = ProcessInfo.processInfo.environment["WP07_PORT"], UInt16(port) != nil else {
            throw Failure(message: "isolated loopback port unavailable")
        }
        let notes = NoteStore.shared
        let operations = LibraryOperations.shared
        let edges = EdgeTabs.shared
        let target = try seed(name: noteID, label: "投放")
        let conflict = try seed(name: conflictID, label: "冲突")
        let dirty = try seed(name: dirtyID, label: "草稿")
        var action = try required(edges.optionsForAction(at: NSEvent.mouseLocation), "AI ear draft applies to current library")
        action.label = "概要"
        action.aiAction = .init(preset: .summarize)
        edges.updateItem(action)
        let library = target.libraryID
        let history = try operations.ready(expectedLibraryID: library)

        let preferences = Settings.shared
        preferences.aiEnabled = true
        preferences.aiBaseURL = "http://127.0.0.1:\(port)/v1"
        preferences.aiModelName = "WP09 loopback text"
        preferences.aiVisionModelName = "WP09 loopback images"
        preferences.aiVisionImageLimit = 4
        try AIKeychain.save("wp09-isolated-only")

        let imageURL = root.appendingPathComponent("wp09-fixture.png")
        try imagePNG().write(to: imageURL)
        let items: [(NSPasteboard.PasteboardType, Data)] = [
            (.string, Data("Isolated drag text".utf8)),
            (.URL, Data("https://example.test/wp09/reference?q=local".utf8)),
            (.fileURL, Data(imageURL.absoluteString.utf8))
        ]
        let view = try required(edges.wp09Ear(target), "note ear is a live AppKit view")
        let actionView = try required(edges.wp09Ear(action), "AI action has an independent live AppKit view")
        let manager = NoteWindowManager.shared
        let editing = try required(manager.open(noteID, focus: false, createIfMissing: false), "clean target has an open editor")
        try await wait("clean source editor ready", until: { editing.editorView?.hasLoadedDocumentForPresentation == true })
        try require(view.window?.frame.size == view.bounds.size && view.window?.canBecomeKey == false &&
                    actionView.window?.canBecomeMain == false && edges.wp09NonTargetRegistrations == 0,
                    "destinations register only individual tab views, with no extra hit or key window")
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let keyWindow = NSApp.keyWindow?.windowNumber
        let beforeHover = WP07EdgeCounters.shared.read()
        try withBoard(items) { board in
            let sender = WP09DraggingInfo(view: view, pasteboard: board)
            let center = sender.draggingLocation
            sender.draggingLocation.x = view.bounds.maxX + 10
            try require(view.draggingEntered(sender).isEmpty && !view.performDragOperation(sender), "outside the ear is rejected")
            sender.draggingLocation = center
            sender.draggingSourceOperationMask = .move
            try require(view.draggingEntered(sender).isEmpty, "a move-only drag cannot consume the source")
            sender.draggingSourceOperationMask = .copy
            try require(view.draggingEntered(sender) == .copy && view.showsDropHighlight, "valid note hover shows the local highlight")
            view.draggingExited(sender)
            try require(!view.showsDropHighlight && WP07EdgeCounters.shared.read() == beforeHover, "exiting hover removes highlight without storage writes")
            try require(view.prepareForDragOperation(sender) && view.performDragOperation(sender), "real AppKit destination accepts text, URL and file image on release")
        }
        try await wait("note WAL write", until: { notes.load(noteID).contains("Isolated drag text") })
        let committed = try Data(contentsOf: notes.url(for: noteID))
        let noteResult = try required(history.history(target: .note(noteID)).first(where: { $0.status == .committed }), "one persisted note-drop transaction")
        let assets = noteResult.operation.attachmentReferences.sorted()
        try require(committed.starts(with: original) && notes.load(noteID).contains("https://example.test/wp09/reference") &&
                    notes.load(noteID).contains("attachments/") && notes.load(noteID).contains(L10n.text("采集时间（UTC）")) &&
                    !notes.load(noteID).contains(root.path) && assets.count == 1,
                    "append preserves original CRLF bytes and includes explicit URL plus one relative attachment")
        var updatedEditor = await openedText(editing)
        for _ in 0..<20 where !updatedEditor.contains("Isolated drag text") {
            try await Task.sleep(for: .milliseconds(50))
            updatedEditor = await openedText(editing)
        }
        try require(updatedEditor.contains("Isolated drag text"), "open clean editor refreshes to the written Markdown")
        try require(assets.allSatisfy { FileManager.default.fileExists(atPath: notes.attachmentsDir.appendingPathComponent($0).path) },
                    "relative attachment resolves in the isolated Markdown library")
        try require(NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground && NSApp.keyWindow?.windowNumber == keyWindow,
                    "ordinary hover and writeback preserve foreground PID and key window")

        let conflictView = try required(edges.wp09Ear(conflict), "conflict target ear exists")
        try withBoard([(.string, Data("Must never overwrite live edit".utf8))]) { board in
            let sender = WP09DraggingInfo(view: conflictView, pasteboard: board)
            try require(conflictView.performDragOperation(sender), "queue drop before racing external edit")
            try external.write(to: notes.url(for: conflictID), options: .atomic)
        }
        try await Task.sleep(for: .milliseconds(350))
        try require(try Data(contentsOf: notes.url(for: conflictID)) == external && history.history(target: .note(conflictID)).isEmpty,
                    "external version wins the CAS without a drop transaction or overwrite")

        let dirtyPanel = try required(manager.open(dirtyID, focus: false, createIfMissing: false), "dirty fixture note is open")
        try await wait("dirty editor ready", until: { dirtyPanel.editorView?.hasLoadedDocumentForPresentation == true })
        let dirtyEditor = try required(dirtyPanel.editorView, "dirty note has WebKit")
        let dirtyText = "Unsaved WP09 editor text"
        let appended = await withCheckedContinuation { continuation in
            dirtyEditor.appendMarkdown("\n\n" + dirtyText) { continuation.resume(returning: $0) }
        }
        try require(appended, "fixture injects real unsaved WebKit changes")
        try await wait("dirty body reaches pending buffer", until: { notes.pendingMarkdown(for: dirtyID)?.contains(dirtyText) == true })
        notes.wp08HoldScheduledAutosave()
        let dirtyView = try required(edges.wp09Ear(dirty), "dirty target ear still visible")
        try withBoard([(.string, Data("Drop must not overwrite this editor".utf8))]) { board in
            try require(dirtyView.performDragOperation(WP09DraggingInfo(view: dirtyView, pasteboard: board)), "queue a drop into an open dirty editor")
        }
        try await Task.sleep(for: .milliseconds(350))
        let dirtyOnscreen = await openedText(dirtyPanel)
        try require(try Data(contentsOf: notes.url(for: dirtyID)) == original && history.history(target: .note(dirtyID)).isEmpty &&
                    dirtyOnscreen.contains(dirtyText) && notes.pendingMarkdown(for: dirtyID)?.contains(dirtyText) == true,
                    "dirty editor and pending body survive rejected drop, with no file or WAL write")

        let initialOps = try history.history().count
        let initialStorage = try storage(root)
        try withBoard([(.string, Data("WP09 cancelled text".utf8))]) { board in
            let sender = WP09DraggingInfo(view: actionView, pasteboard: board)
            try require(actionView.performDragOperation(sender), "real AI ear accepts text drop for review")
        }
        try await wait("text drop preview", until: { EdgeDropAI.currentSession?.staged != nil })
        EdgeDropAI.currentSession?.cancel()
        try await Task.sleep(for: .milliseconds(130))
        try require(try storage(root) == initialStorage && !FileManager.default.fileExists(atPath: root.appendingPathComponent("request-count").path),
                    "cancelled text review emits no request and leaves all tracked storage and counters unchanged")

        try withBoard([(.string, Data("WP09 approved image caption".utf8)), (.png, try Data(contentsOf: imageURL))]) { board in
            let sender = WP09DraggingInfo(view: actionView, pasteboard: board)
            try require(actionView.performDragOperation(sender), "real AI ear accepts image and text for review")
        }
        try await wait("vision drop frozen preview", until: { EdgeDropAI.currentSession?.staged != nil })
        let session = try required(EdgeDropAI.currentSession, "AI result session exists")
        let staged = try required(session.staged, "frozen review exists")
        try require(try storage(root) == initialStorage && staged.messages.contains(where: { !$0.imageURLs.isEmpty }) &&
                    !FileManager.default.fileExists(atPath: root.appendingPathComponent("request-count").path),
                    "image is visible in the frozen preview before any external request or local write")
        try staged.body.write(to: root.appendingPathComponent("approved.json"))
        session.approve(staged.id)
        session.approve(staged.id)
        try await wait("streamed and complete AI response", until: { session.isComplete && !session.answer.isEmpty })
        try require(try history.history().count == initialOps &&
                    Data(contentsOf: root.appendingPathComponent("request.json")) == staged.body &&
                    String(contentsOf: root.appendingPathComponent("request-count"), encoding: .utf8) == "1",
                    "duplicate approval consumes one grant and streamed reply remains preview-only")
        session.save(.draft)
        try await wait("explicit draft save", until: { session.operationID != nil })
        let aiDraft = try required(session.operationID, "AI draft WAL operation id exists")
        try require(try history.history().count == initialOps + 1, "explicit result save creates exactly one durable AI operation")

        let beforeAIWrite = try Data(contentsOf: notes.url(for: noteID))
        try withBoard([(.string, Data("WP09 approved note action".utf8))]) { board in
            try require(actionView.performDragOperation(WP09DraggingInfo(view: actionView, pasteboard: board)), "AI ear text drop stages a separate review")
        }
        try await wait("second frozen review", until: { EdgeDropAI.currentSession?.staged != nil })
        let noteSession = try required(EdgeDropAI.currentSession, "second result session")
        let notePreview = try required(noteSession.staged, "second approved-body preview")
        try notePreview.body.write(to: root.appendingPathComponent("approved-2.json"))
        noteSession.approve(notePreview.id)
        try await wait("second one-use response", until: { noteSession.isComplete })
        noteSession.save(.note, target: .init(name: noteID, identity: target.identity))
        try await wait("explicit named note WAL save", until: { noteSession.operationID != nil })
        let aiNote = try required(noteSession.operationID, "AI note WAL operation id exists")
        try require(try Data(contentsOf: notes.url(for: noteID)).starts(with: beforeAIWrite) && history.history().count == initialOps + 2,
                    "explicit AI note write keeps earlier source and creates its own WAL transaction")

        TeleprompterCoordinator.shared.emergencyHide()
        try withBoard([(.string, Data("WP09 protected test".utf8))]) { board in
            let sender = WP09DraggingInfo(view: actionView, pasteboard: board)
            try require(actionView.draggingEntered(sender).isEmpty && !actionView.performDragOperation(sender) && EdgeDropAI.currentSession == nil,
                        "meeting protection withdraws result and rejects the former destination")
        }
        TeleprompterCoordinator.shared.endSession()
        try require(notes.flushPendingWrite(for: dirtyID), "independent normal autosave still writes the preserved editor draft")
        try JSONEncoder().encode(Receipt(library: library, note: noteResult.operationID, aiDraft: aiDraft, aiNote: aiNote, attachments: assets))
            .write(to: root.appendingPathComponent("wp09-receipt.json"))
        print("PASS WP09 native drops, focus, conflict, preview, request, writes and protection")
    }

    static func undo(root: URL) async throws {
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: root.appendingPathComponent("wp09-receipt.json")))
        let operations = LibraryOperations.shared
        let store = try operations.ready(expectedLibraryID: receipt.library)
        for id in [receipt.aiNote, receipt.aiDraft, receipt.note] {
            let result: Result<ReversibleOperationStore.Record, Error> = await withCheckedContinuation { continuation in
                operations.undo(id, expectedLibraryID: receipt.library, completion: { continuation.resume(returning: $0) })
            }
            try require(try result.get().status == .undone && store.undo(id).status == .undone, "independent-process undo is durable and idempotent")
        }
        let notes = NoteStore.shared
        try require(try Data(contentsOf: notes.url(for: noteID)) == original && Data(contentsOf: notes.url(for: conflictID)) == external,
                    "undo restores exact Markdown bytes without touching external conflict file")
        try require(try operations.drafts.entries(in: receipt.library).isEmpty, "independent undo removes AI draft state")
        try require(try receipt.attachments.allSatisfy { name in
            try store.protectedAttachmentNames().contains(name) &&
                FileManager.default.fileExists(atPath: notes.attachmentsDir.appendingPathComponent(name).path)
        }, "undo detaches images and retains redo history attachment protection")
    }

    private static func seed(name: String, label: String) throws -> EdgeTabItem {
        let notes = NoteStore.shared
        let id = try notes.createEmptyNote(named: name)
        try original.write(to: notes.url(for: id), options: .atomic)
        let identity = try required(notes.appearanceIdentity(for: id), "temporary note identity")
        var item = try required(EdgeTabs.shared.optionsFor(identity, at: NSEvent.mouseLocation, title: id), "temporary display slot")
        item.label = label
        EdgeTabs.shared.updateItem(item)
        return item
    }

    private static func withBoard(_ values: [(NSPasteboard.PasteboardType, Data)], _ action: (NSPasteboard) throws -> Void) rethrows {
        let board = NSPasteboard(name: .init("wp09-isolated-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let items = values.map { type, data -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setData(data, forType: type)
            return item
        }
        board.clearContents()
        precondition(board.writeObjects(items))
        try action(board)
    }

    private static func imagePNG() throws -> Data {
        let pixels = try required(CGContext(data: nil, width: 18, height: 14, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "fixture bitmap")
        pixels.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        pixels.fill(CGRect(x: 0, y: 0, width: 9, height: 14))
        pixels.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        pixels.fill(CGRect(x: 9, y: 0, width: 9, height: 14))
        let bitmap = NSBitmapImageRep(cgImage: try required(pixels.makeImage(), "fixture raster"))
        return try required(bitmap.representation(using: .png, properties: [:]), "fixture PNG")
    }

    private static func openedText(_ panel: NotePanel) async -> String {
        guard let editor = panel.editorView else { return "" }
        return await withCheckedContinuation { continuation in
            editor.evaluate("document.querySelector('.bn-editor')?.innerText ?? ''") {
                continuation.resume(returning: $0 as? String ?? "")
            }
        }
    }

    private static func storage(_ root: URL) throws -> Storage {
        var files: [String: Data] = [:]
        for folder in ["notes", "appearance", "edge-tabs", "reversible"] {
            let directory = root.appendingPathComponent(folder, isDirectory: true)
            let keys: Set<URLResourceKey> = [.isRegularFileKey]
            let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys))
            while let file = entries?.nextObject() as? URL {
                if try file.resourceValues(forKeys: keys).isRegularFile == true {
                    files[file.path] = try Data(contentsOf: file)
                }
            }
        }
        return Storage(files: files, counters: WP07EdgeCounters.shared.read())
    }

    private static func wait(_ label: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(message: label)
    }

    private static func required<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(message: label) }
        return value
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try condition() else { throw Failure(message: label) }
        print("PASS WP09 \(label)")
    }
}
