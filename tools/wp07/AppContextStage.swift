// Compiled only in the isolated application copy prepared by tools/wp07/prepare.py.
import AppKit

@MainActor
enum WP08AppContextStage {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct FileState: Equatable {
        let bytes: Data
        let modified: Date?
        let fileNumber: UInt64?
    }

    private struct Storage {
        let files: [String: FileState]
        let preferences: NSDictionary
        let counters: WP07EdgeCounters.Snapshot
    }

    private struct Measurement: Codable {
        let label: String
        let milliseconds: Double
        let notificationReturnMilliseconds: Double
        let foregroundUnchanged: Bool
        let keyWindowUnchanged: Bool
    }

    static func run(root: URL) async throws {
        guard let own = Bundle.main.bundleIdentifier, own.hasPrefix("com.xy.floatnotes.wp07."),
              NSRunningApplication.current.bundleIdentifier == own,
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { throw Failure(message: "isolated own/Finder/Dock activation fixture requires a logged-in graphical session") }

        let edges = EdgeTabs.shared
        let manager = NoteWindowManager.shared
        let notes = NoteStore.shared
        let matching = try makeTab("WP08 Finder only", label: "绑定", order: 1, bindings: ["com.apple.finder"])
        let other = try makeTab("WP08 Dock only", label: "其他", order: 3, bindings: ["com.apple.dock"])
        let global = try makeTab("WP08 Global one", label: "全局", order: 0, bindings: [])
        let last = try makeTab("WP08 Global two", label: "排序", order: 2, bindings: [])
        for item in [matching, other, global, last] { edges.updateItem(item) }

        var measures: [Measurement] = []
        let setup = try storage(root: root, domain: own)
        measures.append(try await activation(finder, "matched tabs inserted") {
            edges.activeContextBundleID == "com.apple.finder" &&
                edges.wp07Probe(matching.identity).tabWindow != nil &&
                edges.wp07Probe(other.identity).tabWindow == nil && edges.wp07Probe(global.identity).tabWindow != nil
        })
        try sameStorage(setup, root: root, domain: own, phase: "initial notified activation")
        guard let globalNumber = edges.wp07Probe(global.identity).tabWindow,
              let matchingNumber = edges.wp07Probe(matching.identity).tabWindow else {
            throw Failure(message: "matched and global windows were not actually created")
        }
        try require(edges.applicationHiddenItems.map(\.identity).contains(other.identity), "temporarily hidden binding remains available to the menu")
        try require(edges.wp08Hover(matching), "synthetic hover uses the real native rendering path")
        guard let peekNumber = edges.wp08PeekWindowNumber, let pinNumber = edges.wp08PeekControlWindowNumber else {
            throw Failure(message: "actual Peek window and lock button are required")
        }
        try require(edges.wp07Probe(matching.identity).previewLightweight && manager.editor(for: "WP08 Finder only") == nil,
                    "Peek uses a non-key pass-through native summary without an editor")
        let beforePeek = try storage(root: root, domain: own)
        measures.append(try await activation(.current, "self activation preserves original bound and Peek windows") {
            edges.activeContextBundleID == "com.apple.finder" && edges.wp08PeekWindowNumber == peekNumber &&
                edges.wp07Probe(matching.identity).tabWindow == matchingNumber
        })
        measures.append(try await activation(dock, "binding retracts ear, Peek and lock control") {
            edges.activeContextBundleID == "com.apple.dock" && edges.wp07Probe(matching.identity).state == .resting &&
                edges.wp07Probe(matching.identity).tabWindow == nil && edges.wp08PeekWindowNumber == nil &&
                edges.wp08PeekControlWindowNumber == nil && edges.wp07Probe(global.identity).tabWindow == globalNumber &&
                edges.wp07Probe(other.identity).tabWindow != nil &&
                !isOnScreen(matchingNumber) && !isOnScreen(peekNumber) && !isOnScreen(pinNumber)
        })
        try sameStorage(beforePeek, root: root, domain: own, phase: "self activation and Peek retraction")
        edges.lock(.init(tabID: matching.tabID, displayKey: matching.displayKey))
        try require(manager.editor(for: "WP08 Finder only") == nil && edges.wp08PeekWindowNumber == nil,
                    "a hidden row cannot be locked by a stale context action")

        measures.append(try await activation(finder, "matching context restores the tab without reopening Peek") {
            edges.activeContextBundleID == "com.apple.finder" && edges.wp07Probe(matching.identity).tabWindow != nil &&
                edges.wp07Probe(matching.identity).state == .resting && edges.wp08PeekWindowNumber == nil
        })
        edges.wp08Lock(matching)
        try await wait("locked editor ready") {
            manager.panel(for: "WP08 Finder only")?.editorView?.hasLoadedDocumentForPresentation == true
        }
        let noteID = "WP08 Finder only"
        guard let panel = manager.panel(for: noteID), let editor = panel.editorView, panel.isVisible else {
            throw Failure(message: "actual locked note panel and WKWebView are required")
        }
        let panelNumber = panel.windowNumber
        let marker = "WP08 pending edit retained across context change"
        let appended = await withCheckedContinuation { continuation in
            editor.appendMarkdown("\n\n" + marker) { continuation.resume(returning: $0) }
        }
        try require(appended, "fixture staged a real WebKit Markdown edit")
        try await wait("real editor callback buffered dirty Markdown") { notes.pendingMarkdown(for: noteID)?.contains(marker) == true }
        notes.wp08HoldScheduledAutosave()
        let beforeLock = try storage(root: root, domain: own)
        try require(Data(contentsOf: notes.url(for: noteID)).range(of: Data(marker.utf8)) == nil,
                    "dirty marker is absent from the real file before activation")

        measures.append(try await activation(.current, "self activation keeps the locked WKWebView visible") {
            panel.isVisible && manager.editor(for: noteID) === editor && edges.activeContextBundleID == "com.apple.finder"
        })
        measures.append(try await activation(dock, "dirty locked side page withdraws without closing", diagnostic: {
            "context=\(edges.activeContextBundleID ?? "unknown") state=\(edges.wp07Probe(matching.identity).state) " +
                "ear=\(edges.wp07Probe(matching.identity).tabWindow != nil) appKitVisible=\(panel.isVisible) " +
                "windowServerVisible=\(isOnScreen(panelNumber)) samePanel=\(manager.panel(for: noteID) === panel) " +
                "sameEditor=\(manager.editor(for: noteID) === editor) dirty=\(notes.hasPendingWrite(noteID))"
        }) {
            edges.activeContextBundleID == "com.apple.dock" && edges.wp07Probe(matching.identity).state == .resting &&
                edges.wp07Probe(matching.identity).tabWindow == nil && !panel.isVisible && !isOnScreen(panelNumber) &&
                manager.panel(for: noteID) === panel && manager.editor(for: noteID) === editor &&
                notes.pendingMarkdown(for: noteID)?.contains(marker) == true
        })
        measures.append(try await activation(finder, "matching context shows the ear and leaves the suspended side page closed") {
            edges.activeContextBundleID == "com.apple.finder" && edges.wp07Probe(matching.identity).tabWindow != nil &&
                !panel.isVisible && manager.editor(for: noteID) === editor
        })
        try await Task.sleep(nanoseconds: 120_000_000)
        try sameStorage(beforeLock, root: root, domain: own, phase: "locked side-page switches and deferred window callbacks")
        let text: String? = await withCheckedContinuation { continuation in
            editor.evaluate("document.querySelector('.bn-editor')?.innerText ?? ''") { continuation.resume(returning: $0 as? String) }
        }
        try require(text?.contains(marker) == true && notes.pendingMarkdown(for: noteID)?.contains(marker) == true,
                    "both WebKit content and the pending note snapshot survive suspended presentation")
        edges.wp08Lock(matching)
        try require(panel.isVisible && manager.panel(for: noteID) === panel && manager.editor(for: noteID) === editor,
                    "explicit reopen reuses the already loaded editor and the dirty note")
        measures.append(try await activation(dock, "second locked withdrawal also preserves the editor") { !panel.isVisible })
        try require(notes.flushPendingWrite(for: noteID) && Data(contentsOf: notes.url(for: noteID)).range(of: Data(marker.utf8)) != nil,
                    "an explicit later flush still saves the retained Markdown normally")

        let hiddenBeforeRanking = edges.item(for: matching.identity)
        edges.moveItem(last.identity, by: -1)
        try require(edges.item(for: matching.identity) == hiddenBeforeRanking &&
                    edges.item(for: last.identity)?.orderIndex == global.orderIndex,
                    "visible-only ranking action reuses the visible slot and keeps the hidden row")
        let beforeRank = try storage(root: root, domain: own)
        guard let rankStart = edges.wp08StartRank(last) else { throw Failure(message: "native rank gesture could not start") }
        let rankEnd = CGPoint(x: rankStart.x, y: rankStart.y - 80)
        edges.wp08MoveRank(to: rankEnd)
        try require(edges.wp08HasRankDraft, "rank gesture staged a visible movement in memory")
        measures.append(try await activation(.current, "self activation keeps an admitted rank draft") { edges.wp08HasRankDraft })
        measures.append(try await activation(finder, "different context cancels native ranking without saving", compareKeyWindow: false) {
            edges.activeContextBundleID == "com.apple.finder" && !edges.isArranging && !edges.wp08HasRankDraft
        })
        edges.wp08ReleaseRank(at: rankEnd)
        try sameStorage(beforeRank, root: root, domain: own, phase: "context change cancels an active rank gesture and stale mouse-up")
        try require(edges.item(for: matching.identity) == hiddenBeforeRanking, "pending rank never modifies hidden binding or its order")

        edges.beginCapture()
        let beforeCapture = try storage(root: root, domain: own)
        measures.append(try await activation(dock, "capture suppression survives application switch") {
            edges.activeContextBundleID == "com.apple.dock" && edges.wp07Probe(global.identity).tabWindow == nil &&
                edges.wp07Probe(other.identity).tabWindow == nil
        })
        try sameStorage(beforeCapture, root: root, domain: own, phase: "suppressed switch")
        edges.endCapture()
        try await wait("active-context mask restored after capture") {
            edges.wp07Probe(global.identity).tabWindow != nil && edges.wp07Probe(other.identity).tabWindow != nil &&
                edges.wp07Probe(matching.identity).tabWindow == nil && !panel.isVisible
        }

        try await verifyMenus(item: matching, noteID: noteID, finder: finder, dock: dock)

        let output = JSONEncoder()
        output.outputFormatting = [.prettyPrinted, .sortedKeys]
        try output.encode(measures).write(to: root.appendingPathComponent("wp08-app-context-timings.json"))
        print(String(format: "PASS WP08 native %d notifications, max %.3f ms (150 ms limit), no foreground activation",
                     measures.count, measures.map(\.milliseconds).max() ?? 0))
    }

    private static func makeTab(_ title: String, label: String, order: Int, bindings: [String]) throws -> EdgeTabItem {
        let notes = NoteStore.shared
        let noteID = try notes.createEmptyNote(named: title)
        try require(notes.replaceAll(noteID, with: "# \(title)\n\nIsolated WP08 fixture.\n"), "seed only isolated note \(title)")
        guard let identity = notes.appearanceIdentity(for: noteID),
              var item = EdgeTabs.shared.optionsFor(identity, at: NSEvent.mouseLocation, title: title)
        else { throw Failure(message: "temporary note identity or display unavailable") }
        item.label = label
        item.orderIndex = order
        item.boundAppBundleIDs = bindings
        return item
    }

    private static func verifyMenus(item: EdgeTabItem, noteID: String, finder: NSRunningApplication,
                                    dock: NSRunningApplication) async throws {
        let edges = EdgeTabs.shared
        let dockName = dock.localizedName ?? "com.apple.dock"
        let finderName = finder.localizedName ?? "com.apple.finder"
        guard let scope = edges.appScopeMenu(for: item.identity)?.submenu,
              let add = scope.item(withTitle: L10n.text("同时在「\(dockName)」显示")),
              let only = scope.item(withTitle: L10n.text("仅在「\(dockName)」显示")) else {
            throw Failure(message: "scope submenu does not expose the current external app")
        }
        try require(scope.item(withTitle: L10n.text("全局显示（默认）"))?.state == .off && only.state == .off,
                    "scope menu describes the existing single app binding")
        try send(add)
        try require(edges.item(for: item.identity)?.boundAppBundleIDs == ["com.apple.finder", "com.apple.dock"],
                    "the real menu command appends the second app and preserves selection order")
        guard let updated = edges.appScopeMenu(for: item.identity)?.submenu,
              let remove = updated.item(withTitle: finderName), remove.state == .on else {
            throw Failure(message: "individual bound app with tick not found")
        }
        try send(remove)
        try require(edges.item(for: item.identity)?.boundAppBundleIDs == ["com.apple.dock"],
                    "sending the checked bound-app action removes only that app")

        _ = try await activation(finder, "modified binding becomes hidden in the original application") {
            edges.activeContextBundleID == "com.apple.finder" && edges.wp07Probe(item.identity).tabWindow == nil
        }
        guard let hidden = edges.settingsMenu().item(withTitle: L10n.text("因应用绑定隐藏的标签"))?.submenu,
              let recovery = hidden.items.first(where: { $0.title.contains(noteID) && $0.title.contains(dockName) })?.submenu,
              let open = recovery.item(withTitle: L10n.text("打开笔记")),
              let restore = recovery.item(withTitle: L10n.text("恢复为全局显示")) else {
            throw Failure(message: "menu-bar hidden recovery does not identify the title and bound app")
        }
        try send(open)
        try require(NoteWindowManager.shared.panel(for: noteID)?.isVisible == true &&
                    NoteWindowManager.shared.panel(for: noteID)?.isInEdgePage == false &&
                    edges.item(for: item.identity)?.boundAppBundleIDs == ["com.apple.dock"],
                    "explicit status-menu open recovers the note as a free window without changing its binding")
        try send(restore)
        try require(edges.item(for: item.identity)?.boundAppBundleIDs == [] &&
                    edges.appScopeMenu(for: item.identity)?.submenu?.item(withTitle: L10n.text("全局显示（默认）"))?.state == .on &&
                    edges.wp07Probe(item.identity).tabWindow != nil,
                    "restoring global from the hidden submenu shows the tab and ticks global")
    }

    private static func send(_ item: NSMenuItem) throws {
        guard item.isEnabled, let action = item.action, let target = item.target,
              NSApp.sendAction(action, to: target, from: item) else { throw Failure(message: "menu action failed: \(item.title)") }
    }

    private static func activation(_ app: NSRunningApplication, _ label: String, compareKeyWindow: Bool = true,
                                   diagnostic: (() -> String)? = nil, until observed: () -> Bool) async throws -> Measurement {
        guard let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw Failure(message: "frontmost PID unavailable during \(label)")
        }
        let keyWindow = NSApp.keyWindow?.windowNumber
        let start = ProcessInfo.processInfo.systemUptime
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
            object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: app])
        let notificationReturn = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        var satisfied = observed()
        while !satisfied && ProcessInfo.processInfo.systemUptime - start < 0.150 {
            try await Task.sleep(nanoseconds: 2_000_000)
            satisfied = observed()
        }
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        let foregroundUnchanged = NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground
        let keyUnchanged = NSApp.keyWindow?.windowNumber == keyWindow
        let timing = String(format: "notification %@ took %.3f ms (observer %.3f ms), foreground unchanged: %@, key unchanged: %@",
                            label, elapsed, notificationReturn, String(foregroundUnchanged), String(keyUnchanged))
        guard satisfied && elapsed <= 150 && foregroundUnchanged && (!compareKeyWindow || keyUnchanged) else {
            throw Failure(message: timing + (diagnostic.map { " · " + $0() } ?? ""))
        }
        print("PASS WP08 native \(timing)")
        return .init(label: label, milliseconds: elapsed, notificationReturnMilliseconds: notificationReturn,
                     foregroundUnchanged: foregroundUnchanged, keyWindowUnchanged: keyUnchanged)
    }

    private static func isOnScreen(_ window: Int) -> Bool {
        guard window > 0 else { return false }
        let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[String: Any]]
        return windows?.first?[kCGWindowOwnerPID as String] as? Int32 == ProcessInfo.processInfo.processIdentifier &&
            windows?.first?[kCGWindowIsOnscreen as String] as? Bool == true
    }

    private static func storage(root: URL, domain: String) throws -> Storage {
        var files: [String: FileState] = [:]
        for name in ["notes", "appearance", "edge-tabs", "reversible"] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
            else { throw Failure(message: "fixture folder could not be enumerated: \(name)") }
            for case let file as URL in enumerator {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                let key = String(file.path.dropFirst(root.path.count + 1))
                files[key] = try .init(bytes: Data(contentsOf: file), modified: attributes[.modificationDate] as? Date,
                                       fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
            }
        }
        let defaults = NSDictionary(dictionary: UserDefaults.standard.persistentDomain(forName: domain) ?? [:])
        return .init(files: files, preferences: defaults, counters: WP07EdgeCounters.shared.read())
    }

    private static func sameStorage(_ before: Storage, root: URL, domain: String, phase: String) throws {
        let after = try storage(root: root, domain: domain)
        try require(after.counters == before.counters && after.files == before.files && after.preferences == before.preferences,
                    "\(phase): zero frame, edge, Markdown, session and WAL writes; file bytes, metadata and preferences unchanged")
    }

    private static func wait(_ label: String, until observed: () -> Bool) async throws {
        for _ in 0..<160 {
            if observed() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw Failure(message: label)
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try condition() else { throw Failure(message: label) }
        print("PASS WP08 native \(label)")
    }
}
