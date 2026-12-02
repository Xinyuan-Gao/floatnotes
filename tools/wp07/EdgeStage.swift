// Compiled only in the WP07 isolated application copy.
import AppKit

final class WP07EdgeCounters: @unchecked Sendable {
    static let shared = WP07EdgeCounters()
    struct Snapshot: Equatable, Codable {
        fileprivate(set) var frameSubmissions = 0
        fileprivate(set) var frameWrites = 0
        fileprivate(set) var edgeWrites = 0
        fileprivate(set) var noteWrites = 0
        fileprivate(set) var sessionWrites = 0
        fileprivate(set) var walWrites = 0
    }

    private let lock = NSLock()
    private var state = Snapshot()

    func recordFrameSubmission() { lock.withLock { state.frameSubmissions += 1 } }
    func recordFrameWrite() { lock.withLock { state.frameWrites += 1 } }
    func recordEdgeWrite() { lock.withLock { state.edgeWrites += 1 } }
    func recordNoteWrite() { lock.withLock { state.noteWrites += 1 } }
    func recordSessionWrite() { lock.withLock { state.sessionWrites += 1 } }
    func recordWALWrite() { lock.withLock { state.walWrites += 1 } }
    func read() -> Snapshot { lock.withLock { state } }
}

@MainActor
enum WP07EdgeStage {
    static let legacyNoteID = "WP07 Legacy Main"
    static let legacyTodayID = "2024-01-13 今日笔记"
    static let legacyAssetName = "wp07-legacy.png"
    static let original = Data("# WP07 Legacy Main\r\n\r\n合成旧笔记正文。\r\n\r\n![旧附件](attachments/wp07-legacy.png)\r\n".utf8)
    static let legacyDaily = Data("# 旧今日笔记\r\n\r\n## 09:10 · 隔离旧摘录\r\n\r\n> 升级前有价值的摘录。\r\n".utf8)
    static let legacyAsset = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==")!
    static let legacyDraftID = UUID(uuidString: "60D332F8-17D6-4136-808A-89301998273F")!

    struct Result {
        let noteID: String
        let todayID: String
        let original: Data
        let legacyAsset: Data
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    enum Phase: String, Codable { case resting, peeking, locked }
    struct Probe: Codable {
        let state: Phase
        let tabFrame: CGRect?
        let tabWindow: Int?
        let tabColor: String?
        let tabPassive: Bool
        let previewFrame: CGRect?
        let previewLightweight: Bool
        let previewStyle: EdgeEarStyle?
        let ghost: Bool
        let ghostPassive: Bool
        let launcherVisible: Bool
    }

    private struct EvidencePoint: Codable {
        let label: String
        let probe: Probe
        let counts: WP07EdgeCounters.Snapshot
        let noteFrame: CGRect?
        let focusedPID: Int32?
        let pointer: CGPoint
    }

    static func seedLegacy(notes: URL, defaults: UserDefaults) throws {
        let home = notes.deletingLastPathComponent().resolvingSymlinksInPath()
        guard CommandLine.arguments.contains("--wp07-primary"),
              isTestRoot(home), notes.lastPathComponent == "notes",
              Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.wp07.") == true,
              try matchesScope(notes, variable: "FLOATNOTES_DEFAULT_NOTES_DIRECTORY"),
              try matchesScope(home.appendingPathComponent("appearance", isDirectory: true),
                               variable: "FLOATNOTES_APPEARANCE_DIRECTORY"),
              try matchesScope(home.appendingPathComponent("edge-tabs", isDirectory: true),
                               variable: "FLOATNOTES_EDGE_TABS_DIRECTORY"),
              defaults.string(forKey: "notesDirectoryPath") == nil else {
            throw Failure(message: "edge legacy seeding refused an unscoped path or bundle")
        }
        let assets = notes.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try original.write(to: notes.appendingPathComponent(legacyNoteID + ".md"), options: [.withoutOverwriting])
        try legacyDaily.write(to: notes.appendingPathComponent(legacyTodayID + ".md"), options: [.withoutOverwriting])
        try legacyAsset.write(to: assets.appendingPathComponent(legacyAssetName), options: [.withoutOverwriting])
        defaults.set("dark", forKey: "theme." + legacyNoteID)
        defaults.set("none", forKey: "bg." + legacyNoteID)
        defaults.set(0.73, forKey: "opacity." + legacyNoteID)
        defaults.set(true, forKey: "showFloatingBall")
    }

    static func run(root: URL) async throws -> Result {
        let safeRoot = root.resolvingSymlinksInPath()
        try require(isTestRoot(safeRoot) && Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.wp07.") == true,
                    "edge fixture bundle and isolated workspace")
        try require(try matchesScope(NoteStore.shared.root, variable: "FLOATNOTES_DEFAULT_NOTES_DIRECTORY"),
                    "edge fixture note path matches scoped override")
        try require(NoteStore.shared.root.resolvingSymlinksInPath().path == safeRoot.appendingPathComponent("notes").path,
                    "edge fixture notes remain in this integration run")
        let manager = NoteWindowManager.shared
        let edges = EdgeTabs.shared
        let store = NoteStore.shared
        guard let identity = store.appearanceIdentity(for: legacyNoteID) else { throw Failure(message: "legacy note identity unavailable") }
        try verifyOldData(root: safeRoot, identity: identity)

        try require(edges.preferences?.ballMode == .dockedTail && Settings.shared.showFloatingBall,
                    "old visible floating ball migrates to docked launcher and preserves legacy visibility")
        try require(edges.preferences?.triggerMode == .hoverAndClick, "old library starts with hover/click mode")
        guard CGPreflightPostEventAccess() else { throw Failure(message: "no existing HID post authorization for controlled native replay") }
        guard let screen = NSScreen.screens.first else {
            throw Failure(message: "no screen")
        }
        let area = screen.visibleFrame
        let initialFrame = NSRect(x: area.minX + area.width * 0.32, y: area.minY + area.height * 0.28,
                                  width: 360, height: 300)
        store.saveFrame(initialFrame, for: legacyNoteID)
        store.flushFrameSaves()
        guard let note = manager.open(legacyNoteID, focus: true, createIfMissing: false) else {
            throw Failure(message: "cannot open upgraded note")
        }
        NSApp.activate(ignoringOtherApps: true)
        note.makeKeyAndOrderFront(nil)
        try await wait("legacy note texture and editor") {
            note.wp07RenderedAppearance?.theme == "dark" && note.editorView?.hasLoadedDocumentForPresentation == true
        }
        try await waitForEditorTheme("dark", note: note)
        try require(note.wp07RenderedAppearance?.background == "none", "migrated appearance read back from native note and WebKit")
        try store.setAppearanceOverrides(.init(background: "none", theme: "light", opacity: 0.81), for: identity)
        try await wait("updated appearance") { note.wp07RenderedAppearance?.theme == "light" }
        try await waitForEditorTheme("light", note: note)
        try require(note.wp07RenderedAppearance?.reducedTransparency == true ||
                    note.wp07RenderedAppearance?.opacity == 0.81, "per-note native render accepts updated appearance")

        let initialOrigin = note.frame.origin
        let ordinaryStart = titlePoint(note)
        let ordinaryEnd = CGPoint(x: ordinaryStart.x + 75, y: ordinaryStart.y + 34)
        var ordinaryHeld = false
        do {
            let before = WP07EdgeCounters.shared.read()
            try await holdDrag(from: ordinaryStart, to: ordinaryEnd, window: note.windowNumber)
            ordinaryHeld = true
            try await wait("live ordinary drag") { manager.isTrackingWindowGeometry && note.frame.origin != initialOrigin }
            try require(WP07EdgeCounters.shared.read() == before, "ordinary native drag writes 0 frame/edge settings while held")
            try savePoint("ordinary-held", in: safeRoot, note: note)
            try post(.leftMouseUp, at: ordinaryEnd)
            ordinaryHeld = false
            try await wait("ordinary drag persisted") {
                let after = WP07EdgeCounters.shared.read()
                return !manager.isTrackingWindowGeometry && after.frameSubmissions == before.frameSubmissions + 1 &&
                    after.frameWrites == before.frameWrites + 1 && after.edgeWrites == before.edgeWrites
            }
            try savePoint("ordinary-released", in: safeRoot, note: note)
            try require(store.loadFrame(for: legacyNoteID) == note.frameForPersistence,
                        "ordinary release persists exactly one frame equal to the final window")
        } catch {
            if ordinaryHeld { try? post(.leftMouseUp, at: ordinaryEnd) }
            throw error
        }

        let dockingStart = titlePoint(note)
        let dockingEnd = CGPoint(x: screen.frame.maxX - 3, y: area.midY)
        var dockingHeld = false
        do {
            let before = WP07EdgeCounters.shared.read()
            try await holdDrag(from: dockingStart, to: dockingEnd, window: note.windowNumber)
            dockingHeld = true
            try await wait("edge dwell shows ghost") { edges.wp07Probe(identity).ghost }
            let ghost = edges.wp07Probe(identity)
            try require(ghost.ghostPassive && WP07EdgeCounters.shared.read() == before,
                        "native edge dwell shows passive ghost and writes 0 frame/edge settings while held")
            try savePoint("edge-held", in: safeRoot, note: note)
            try post(.leftMouseUp, at: dockingEnd)
            dockingHeld = false
            try await wait("release parks the main note and creates a real ear") {
                let probe = edges.wp07Probe(identity)
                return !probe.ghost && probe.tabFrame != nil && manager.panel(for: legacyNoteID) == nil
            }
            let after = WP07EdgeCounters.shared.read()
            try require(after.edgeWrites == before.edgeWrites + 1 && after.frameWrites == before.frameWrites &&
                        after.frameSubmissions == before.frameSubmissions,
                        "dock release persists one edge change and no standalone frame")
            try savePoint("edge-released", in: safeRoot, note: nil)
        } catch {
            if dockingHeld { try? post(.leftMouseUp, at: dockingEnd) }
            throw error
        }

        guard var item = edges.item(for: identity) else { throw Failure(message: "dock did not preserve identity") }
        let tabID = item.tabID
        item.label = "验收"
        item.colorToken = .custom("#C26784")
        edges.updateItem(item)
        try await wait("custom color") { edges.wp07Probe(identity).tabColor == "#C26784" }
        try require(edges.wp07Probe(identity).tabPassive,
                    "colored ear is a passive floating native window")
        try savePoint("colored-ear", in: safeRoot, note: nil)

        let refuge = NSPanel(contentRect: CGRect(x: area.midX - 45, y: area.midY - 30, width: 90, height: 60),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        refuge.contentView = NSTextField(labelWithString: "WP07 synthetic pointer refuge")
        refuge.backgroundColor = .windowBackgroundColor
        refuge.isOpaque = true
        refuge.isFloatingPanel = true
        refuge.hidesOnDeactivate = false
        refuge.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        refuge.level = .floating
        refuge.orderFrontRegardless()
        defer { refuge.orderOut(nil) }
        let refugePoint = CGPoint(x: refuge.frame.midX, y: refuge.frame.midY)
        try await wait("controlled hover-refuge ownership") {
            (try? verifiesWindow(at: refugePoint, window: refuge.windowNumber)) != nil
        }
        try hover(at: refugePoint, window: refuge.windowNumber)
        try await pause(milliseconds: 90)
        guard let earFrame = edges.wp07Probe(identity).tabFrame, let earWindow = edges.wp07Probe(identity).tabWindow else {
            throw Failure(message: "tab has no native frame")
        }
        let earPoint = CGPoint(x: earFrame.midX, y: earFrame.midY)
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        try hover(at: earPoint, window: earWindow)
        try await wait("native floating summary") { edges.wp07Probe(identity).previewFrame != nil }
        try require(edges.wp07Probe(identity).previewLightweight && manager.editor(for: legacyNoteID) == nil &&
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
                    "native hover shows pass-through summary, no full editor and no foreground change")
        try savePoint("peek", in: safeRoot, note: nil)

        try await wait("vertical spine hover expansion settles") { !edges.wp11RailIsAnimating }
        let spineFrame = edges.wp07Probe(identity).tabFrame
        try require(spineFrame?.width == EdgeEarPresentation.verticalSpine.pullWidth,
                    "default spine stays between its resting and expanded widths")
        let styleBefore = WP07EdgeCounters.shared.read()
        try require(edges.setEarStyle(.ribbonBookmark), "style change accepted with a live peek")
        let ribbon = edges.wp07Probe(identity)
        let styleAfter = WP07EdgeCounters.shared.read()
        try require(ribbon.previewStyle == .ribbonBookmark && ribbon.previewLightweight &&
                    ribbon.tabFrame == spineFrame && ribbon.tabWindow == earWindow &&
                    edges.preferences?.earPresentation == .verticalSpine &&
                    manager.editor(for: legacyNoteID) == nil &&
                    styleAfter.edgeWrites == styleBefore.edgeWrites + 1 &&
                    styleAfter.frameSubmissions == styleBefore.frameSubmissions &&
                    styleAfter.frameWrites == styleBefore.frameWrites,
                    "style switch redraws actual peek/window with one preference write and no editor or frame write")
        try savePoint("peek-ribbon", in: safeRoot, note: nil)
        try require(edges.setEarStyle(.tornPaper), "restores default edge material for remaining input replay")

        let rootMenu = NSMenu()
        guard let app = NSApp.delegate as? AppDelegate else { throw Failure(message: "missing live AppDelegate") }
        app.menuNeedsUpdate(rootMenu)
        guard let edgeMenu = rootMenu.items.first(where: { $0.title == "侧边索引标签" })?.submenu,
              let click = edgeMenu.item(withTitle: "仅点击展开"),
              let clickSelector = click.action, let clickTarget = click.target else {
            throw Failure(message: "menu-bar click-only entry unavailable")
        }
        try require(NSApp.sendAction(clickSelector, to: clickTarget, from: click),
                    "menu-bar command exercises actual click-only action")
        try await wait("click-only preview removed") { edges.wp07Probe(identity).previewFrame == nil }
        try hover(at: refugePoint, window: refuge.windowNumber)
        try await pause(milliseconds: 85)
        guard let currentEar = edges.wp07Probe(identity).tabWindow else {
            throw Failure(message: "click-only ear lost its native window")
        }
        try hover(at: earPoint, window: currentEar)
        try await pause(milliseconds: 380)
        try require(edges.preferences?.triggerMode == .clickOnly && edges.wp07Probe(identity).previewFrame == nil,
                    "click-only with a controlled pointer over the ear does not peek")

        try await postVerifiedClick(at: earPoint, window: currentEar)
        try await wait("click-only activation") { manager.panel(for: legacyNoteID)?.isInEdgePage == true }
        try require(manager.editor(for: legacyNoteID) != nil, "actual click-only ear click opens the side-page editor")
        try savePoint("click-only", in: safeRoot, note: manager.panel(for: legacyNoteID))

        edges.setEmergencyHidden(true)
        try await wait("temporary tab suppression") {
            edges.wp07Probe(identity).tabFrame == nil && manager.panel(for: legacyNoteID) == nil
        }
        edges.setBallMode(.hidden)
        app.menuNeedsUpdate(rootMenu)
        try require(!Settings.shared.showFloatingBall && !edges.hasLauncher &&
                    rootMenu.item(withTitle: "笔记目录")?.action != nil &&
                    rootMenu.items.contains(where: { $0.title.contains("会议提词") }),
                    "hidden launcher and suppressed ears retain menu-bar library and meeting entries")
        try require(edges.item(for: identity)?.tabID == tabID, "degrade retains the stable anchor")
        try savePoint("hidden-fallback", in: safeRoot, note: nil)
        edges.setBallMode(.dockedTail)
        edges.setEmergencyHidden(false)
        edges.toggleClickOnly()
        try hover(at: refugePoint, window: refuge.windowNumber)
        try await pause(milliseconds: 90)
        try await wait("restored ear and WindowServer ownership") {
            let state = edges.wp07Probe(identity)
            guard let frame = state.tabFrame, let window = state.tabWindow else { return false }
            return (try? verifiesWindow(at: CGPoint(x: frame.midX, y: frame.midY), window: window)) != nil
        }
        guard let restoredEar = edges.wp07Probe(identity).tabFrame, let restoredWindow = edges.wp07Probe(identity).tabWindow else {
            throw Failure(message: "restored ear geometry unavailable")
        }
        let tearStart = CGPoint(x: restoredEar.midX, y: restoredEar.midY)
        let tearEnd = CGPoint(x: tearStart.x - 185, y: tearStart.y)
        do {
            try await holdDrag(from: tearStart, to: tearEnd, window: restoredWindow)
            try post(.leftMouseUp, at: tearEnd)
        } catch {
            try? post(.leftMouseUp, at: tearEnd)
            throw error
        }
        try await wait("tear becomes independent native panel") {
            guard let current = manager.panel(for: legacyNoteID) else { return false }
            return current.isVisible && !current.isInEdgePage && edges.wp07Probe(identity).state == .resting
        }
        try require(edges.item(for: identity)?.tabID == tabID && edges.item(for: identity)?.colorToken.hexValue == "#C26784",
                    "185 point inward HID drag tears out the same colored tab into a free NotePanel")
        try require(try readOriginalScope(), "upgrade, appearance, drag and side-page kept all seeded original bytes")
        try savePoint("tear-out", in: safeRoot, note: manager.panel(for: legacyNoteID))
        return .init(noteID: legacyNoteID, todayID: legacyTodayID, original: original, legacyAsset: legacyAsset)
    }

    private static func verifyOldData(root: URL, identity: NoteAppearanceIdentity) throws {
        let store = NoteStore.shared
        let backup = NoteAppearanceStore.privateDirectory().appendingPathComponent("legacy-appearance-backup.plist")
        let bytes = try Data(contentsOf: backup)
        let metadata = try FileManager.default.attributesOfItem(atPath: backup.path)
        let content = try PropertyListSerialization.propertyList(from: bytes, options: [], format: nil) as? [String: Any]
        guard let keys = content?["rawPreferences"] as? Data,
              let preferences = try PropertyListSerialization.propertyList(from: keys, options: [], format: nil) as? [String: Any]
        else { throw Failure(message: "legacy appearance backup property list was not readable") }
        try require((metadata[.posixPermissions] as? NSNumber)?.intValue == 0o600 &&
                    preferences["theme." + legacyNoteID] as? String == "dark" &&
                    preferences["opacity." + legacyNoteID] as? Double == 0.73,
                    "real startup appearance backup is 0600 and contains original synthetic migrated settings")
        try require(store.appearanceOverrides(for: identity) == .init(background: "none", theme: "dark", opacity: 0.73) &&
                    store.resolveAppearanceIdentity(identity) == legacyNoteID,
                    "real migrated note appearance is bound to the current file")
        try require(try readOriginalScope(), "legacy Markdown, daily note and linked asset byte-identical after startup migration")

        let recovery = root.appendingPathComponent("appearance-recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.copyItem(at: backup, to: recovery.appendingPathComponent(backup.lastPathComponent))
        let corruptPrimary = recovery.appendingPathComponent("note-appearance.json")
        let damaged = Data("{invalid isolated migration fixture".utf8)
        try damaged.write(to: corruptPrimary)
        do {
            try NoteAppearanceStore(directory: recovery).activate(store.root)
            throw Failure(message: "damaged primary metadata was accepted")
        } catch is Failure { throw Failure(message: "damaged primary metadata was accepted") }
        catch { print("PASS G5 isolated damaged metadata detected \(type(of: error))") }
        try require(try Data(contentsOf: corruptPrimary) == damaged &&
                    Data(contentsOf: recovery.appendingPathComponent(backup.lastPathComponent)) == bytes,
                    "metadata failure preserves damaged primary and intact legacy backup for manual recovery")
        try FileManager.default.moveItem(at: corruptPrimary, to: recovery.appendingPathComponent("damaged-original.json"))
        let restored = NoteAppearanceStore(directory: recovery)
        try restored.activate(store.root)
        guard let recovered = try restored.identity(for: legacyNoteID, in: store.root) else {
            throw Failure(message: "appearance recovery from copied backup missing note")
        }
        try require(try restored.overrides(for: recovered, in: store.root) ==
                    .init(background: "none", theme: "dark", opacity: 0.73) && readOriginalScope(),
                    "replay of the real 0600 backup restores appearance in a disposable metadata copy, without rewriting Markdown or assets")

        let copiedDrafts = DraftLifecycleStore(directory: root.appendingPathComponent("legacy-drafts-copy", isDirectory: true))
        let record = copiedDrafts.url(libraryID: identity.libraryID, id: legacyDraftID)
        try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let legacyCode = try JSONSerialization.data(withJSONObject: [
            "id": legacyDraftID.uuidString, "libraryID": identity.libraryID.uuidString,
            "title": legacyTodayID, "body": String(decoding: legacyDaily, as: UTF8.self)
        ])
        try legacyCode.write(to: record)
        let loaded = try copiedDrafts.snapshot(libraryID: identity.libraryID, id: legacyDraftID)
        let enabled = UserDefaults.standard.bool(forKey: "draftAutoTrash." + identity.libraryID.uuidString)
        let plan = try copiedDrafts.planScan(libraryID: identity.libraryID, now: .distantFuture, autoTrash: enabled) { _ in [] }
        try require(loaded.record.state == .kept && loaded.raw == legacyCode && !enabled &&
                    plan.mutations.isEmpty && plan.cleanupEligible.isEmpty,
                    "legacy daily Markdown stays in place; old metadata defaults to kept and auto-soft-delete defaults off")
    }

    private static func readOriginalScope() throws -> Bool {
        let notes = NoteStore.shared
        return try Data(contentsOf: notes.url(for: legacyNoteID)) == original &&
            Data(contentsOf: notes.url(for: legacyTodayID)) == legacyDaily &&
            Data(contentsOf: notes.attachmentsDir.appendingPathComponent(legacyAssetName)) == legacyAsset
    }

    private static func savePoint(_ label: String, in root: URL, note: NotePanel?) throws {
        guard let identity = NoteStore.shared.appearanceIdentity(for: legacyNoteID) else {
            throw Failure(message: "cannot identify tested note while reading native state")
        }
        let point = EvidencePoint(label: label, probe: EdgeTabs.shared.wp07Probe(identity),
                                  counts: WP07EdgeCounters.shared.read(), noteFrame: note?.frame,
                                  focusedPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                  pointer: NSEvent.mouseLocation)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let folder = root.appendingPathComponent("edge-stage")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(point).write(to: folder.appendingPathComponent(label + ".json"))
    }

    private static func titlePoint(_ window: NSWindow) -> CGPoint {
        CGPoint(x: window.frame.minX + window.frame.width * 0.43, y: window.frame.maxY - 9)
    }

    private static func holdDrag(from start: CGPoint, to end: CGPoint, window: Int) async throws {
        try await wait("drag target belongs to controlled WindowServer process") {
            (try? verifiesWindow(at: start, window: window)) != nil
        }
        try hover(at: start, window: window)
        try await pause(milliseconds: 75)
        try verifiesWindow(at: start, window: window)
        try post(.leftMouseDown, at: start)
        do {
            try await pause(milliseconds: 60)
            for index in 1...14 {
                let fraction = CGFloat(index) / 14
                let point = CGPoint(x: start.x + (end.x - start.x) * fraction,
                                    y: start.y + (end.y - start.y) * fraction)
                try post(.leftMouseDragged, at: point)
                try await pause(milliseconds: 17)
            }
        } catch {
            try? post(.leftMouseUp, at: end)
            throw error
        }
    }

    private static func postVerifiedClick(at point: CGPoint, window: Int) async throws {
        try verifiesWindow(at: point, window: window)
        try post(.leftMouseDown, at: point)
        do {
            try await pause(milliseconds: 60)
            try post(.leftMouseUp, at: point)
        } catch {
            try? post(.leftMouseUp, at: point)
            throw error
        }
    }

    private static func hover(at point: CGPoint, window: Int) throws {
        try verifiesWindow(at: point, window: window)
        try post(.mouseMoved, at: point)
    }

    private static func verifiesWindow(at point: CGPoint, window: Int) throws {
        let target = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[String: Any]]
        let pid = entries?.first?[kCGWindowOwnerPID as String] as? Int32
        guard target == window, window > 0, pid == ProcessInfo.processInfo.processIdentifier else {
            throw Failure(message: "HID start rejected window=\(window) hit=\(target) pid=\(pid ?? -1) point=\(point)")
        }
    }

    private static func post(_ type: CGEventType, at point: CGPoint) throws {
        guard let main = NSScreen.screens.first,
              let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type,
                                  mouseCursorPosition: CGPoint(x: point.x, y: main.frame.maxY - point.y),
                                  mouseButton: .left) else { throw Failure(message: "unable to create scoped HID replay event") }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private static func waitForEditorTheme(_ theme: String, note: NotePanel) async throws {
        guard let editor = note.editorView else { throw Failure(message: "missing native preview editor") }
        for _ in 0..<40 {
            let observed: String? = await withCheckedContinuation { next in
                editor.evaluate("document.body.dataset.paperTheme") { result in
                    next.resume(returning: result as? String)
                }
            }
            if observed == theme { return }
            try await pause(milliseconds: 25)
        }
        throw Failure(message: "WebKit appearance did not expose theme " + theme)
    }

    private static func isTestRoot(_ root: URL) -> Bool {
        root.lastPathComponent.hasPrefix("floatnotes-wp07-integration.") &&
            ["/tmp", "/private/tmp"].contains(root.deletingLastPathComponent().path)
    }

    private static func matchesScope(_ url: URL, variable: String) throws -> Bool {
        guard let configured = ProcessInfo.processInfo.environment[variable] else { return false }
        return URL(fileURLWithPath: configured).resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
    }

    private static func pause(milliseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private static func wait(_ label: String, until predicate: () -> Bool) async throws {
        for _ in 0..<180 {
            if predicate() { return }
            try await pause(milliseconds: 25)
        }
        throw Failure(message: "native condition missing \(label)")
    }

    private static func require(_ valid: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try valid() else { throw Failure(message: label) }
        print("PASS WP07 edges \(label)")
    }
}
