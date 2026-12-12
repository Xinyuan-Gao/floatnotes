// Compiled only into the disposable app made by prepare-interaction-review.py.
import AppKit
import SwiftUI

@MainActor
enum LibraryInteractionCheck {
    static var base: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["FLOATNOTES_INTERACTION_REVIEW"]!) }
    static let library = NoteLibraryWindow.shared
    static var model: NoteLibraryModel { library.model }
    static var window: NSWindow { library.window! }

    static func run() async {
        do {
            require(Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.interactionreview.") == true, "independent preferences domain")
            print("ROOT actual=\(NoteStore.shared.root.path) expected=\(base.appendingPathComponent("notes").path)")
            require(NoteStore.shared.root.resolvingSymlinksInPath().path == base.appendingPathComponent("notes").resolvingSymlinksInPath().path, "synthetic note root")
            if CommandLine.arguments.contains("--geometry-only") {
                try await geometry(NoteWindowManager.shared)
                exit(0)
            }
            if CommandLine.arguments.contains("--restart") {
                let expected = NSRectFromString(try String(contentsOf: base.appendingPathComponent("geometry-frame.txt")))
                guard let panel = NoteWindowManager.shared.open("验收-010", focus: false, createIfMissing: false) else { fail("restart fixture") }
                require(panel.frame == expected, "new process restores accepted offscreen frame")
                print("PASS isolated restart verification")
                fflush(stdout)
                exit(0)
            }
            for index in 0..<132 {
                let id = String(format: "验收-%03d", index)
                let text = index == 3 || index == 109 ? "筛选专用 仅限隔离测试" : "合成笔记 \(index)，不含用户数据。"
                try Data(text.utf8).write(to: NoteStore.shared.url(for: id))
            }
            library.show(openToday: {})
            model.sort = .name
            await wait("load 132 synthetic notes") { model.loaded && model.visibleNotes.count == 132 }
            await pause(0.3)
            await screenshot("01-normal")
            require(await press("LibraryBeginSelection"), "press native SwiftUI selection control")
            await pause(0.1)
            require(model.batchSelection.isSelecting, "selection mode entered")
            require(await press("LibraryDeleteSelected") && window.attachedSheet == nil && !model.isDeleting, "zero selection disables delete")
            let beforeOpen = NoteWindowManager.shared.openCount
            require(await press("LibraryNote.验收-000"), "press whole row in selection mode")
            require(model.batchSelection.ids == ["验收-000"] && NoteWindowManager.shared.openCount == beforeOpen,
                    "row selects without opening")
            require(await press("LibrarySelectAll"), "press select all")
            require(model.batchSelection.ids.count == 132, "select all includes unrealized rows beyond scroll viewport")
            await screenshot("02-all-132-selected")
            window.setContentSize(NSSize(width: 490, height: 400))
            await pause(0.25)
            await screenshot("03-narrow-490")
            require(await press("LibrarySelectAll") && model.batchSelection.ids.isEmpty, "narrow window deselects all")
            require(await press("LibrarySelectAll") && model.batchSelection.ids.count == 132, "narrow window selects all")
            model.query = "筛选专用"
            require(model.visibleNotes.count == 2 && model.batchSelection.ids == ["验收-003", "验收-109"], "search removes hidden selections")
            model.query = ""
            require(model.batchSelection.ids.count == 2, "clearing search does not restore hidden selections")
            require(await press("LibraryCancelSelection"), "press selection cancel")
            require(!model.batchSelection.isSelecting && model.batchSelection.ids.isEmpty, "cancel clears selection")
            require(await press("LibraryNote.验收-000"), "normal single-click opens note")
            await wait("normal row opens correct note") { NoteWindowManager.shared.panel(for: "验收-000") != nil }
            NoteWindowManager.shared.close("验收-000")
            window.setContentSize(NSSize(width: 680, height: 460))
            window.makeKeyAndOrderFront(nil)
            require(await press("LibraryBeginSelection"), "reenter selection")
            model.batchSelection.toggle("验收-000")
            require(model.batchSelection.isSelecting && model.batchSelection.ids == ["验收-000"], "single note selected before confirmation")
            await screenshot("04-before-confirm")
            require(await press("LibraryDeleteSelected"), "open delete confirmation")
            await wait("confirmation sheet appears") { window.attachedSheet != nil }
            require(sheetText().contains("1 篇"), "confirmation displays selected count")
            await screenshot("04-confirm-cancel")
            clickSheetButton("取消")
            await wait("cancel completes") { !model.isDeleting && window.attachedSheet == nil }
            require(FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-000").path), "confirmation cancellation leaves note intact")

            let manager = NoteWindowManager.shared
            guard let opened = manager.open("验收-003", focus: false, createIfMissing: false) else { fail("open deletion fixture") }
            await wait("fixture web editor ready") { opened.editorView?.hasLoadedDocumentForPresentation == true }
            await pause(0.2)
            model.batchSelection.toggle("验收-002")
            model.batchSelection.toggle("验收-003")
            // Inject an existing manager lock in the disposable copy, exercising the real busy failure path.
            manager.notesInOperation.insert("验收-002")
            window.makeKeyAndOrderFront(nil)
            require(await press("LibraryDeleteSelected"), "request mixed opened and closed batch")
            await wait("three-note confirmation") { window.attachedSheet != nil }
            require(sheetText().contains("3 篇"), "batch confirmation displays exact count")
            let typed: Any? = await withCheckedContinuation { continuation in
                opened.editorView!.evaluate("(() => { document.querySelector('.bn-editor').focus(); return document.execCommand('insertText', false, 'SYNTHETIC_UNSAVED'); })()") { continuation.resume(returning: $0) }
            }
            require(typed as? Bool == true, "DOM text input created an actual editor change")
            clickSheetButton("删除 3 篇")
            await wait("batch finishes", timeout: 15) { !model.isDeleting }
            require(!FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-000").path), "closed note deleted through existing gate")
            require(!FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-003").path) && manager.panel(for: "验收-003") == nil,
                    "open note saved, deleted and window closed")
            require(FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-002").path) && model.batchSelection.ids == ["验收-002"],
                    "busy failure stays on disk and selected while other deletions finish")
            let history = try LibraryOperations.shared.ready().history()
            let savedBytes = history.flatMap { $0.operation.changes }.compactMap(\.before).map { String(decoding: $0, as: UTF8.self) }.joined()
            require(savedBytes.contains("SYNTHETIC_UNSAVED"), "latest open editor contents preserved in deletion recovery history")
            await wait("failure summary sheet appears") { window.attachedSheet != nil }
            require(sheetText().contains("已删除 2 篇，1 篇未能删除"), "failure sheet reports exact success and failure counts")
            await screenshot("05-partial-failure")
            clickSheetButton("好")
            await wait("failure sheet closed") { window.attachedSheet == nil }
            manager.notesInOperation.remove("验收-002")
            require(await press("LibraryDeleteSelected"), "retry failed selection")
            await wait("retry confirmation") { window.attachedSheet != nil }
            clickSheetButton("删除 1 篇")
            await wait("successful retry exits selection") { !model.isDeleting && !model.batchSelection.isSelecting }
            require(!FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-002").path), "retry deletes only retained failure")

            try await geometry(manager)
            // A captured identity must not delete a renamed replacement during confirmation.
            model.query = "验收-004"
            await pause(0.1)
            require(await press("LibraryBeginSelection"), "selection before external rename")
            require(await press("LibrarySelectAll"), "select target before external rename")
            require(await press("LibraryDeleteSelected"), "confirm target before external rename")
            await wait("rename-race confirmation") { window.attachedSheet != nil }
            _ = try NoteStore.shared.rename("验收-004", to: "验收-004-已改名")
            try Data("替换文件应保留".utf8).write(to: NoteStore.shared.url(for: "验收-004"))
            clickSheetButton("删除 1 篇")
            await wait("rename-race deletion finishes") { !model.isDeleting }
            require(FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-004").path)
                    && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "验收-004-已改名").path),
                    "captured identity prevents deleting renamed note or replacement")
            if window.attachedSheet != nil { clickSheetButton("好") }
            model.batchSelection.cancel()
            model.query = "验收-005"
            require(await press("LibraryBeginSelection"), "selection before library switch")
            require(await press("LibrarySelectAll"), "select before library switch")
            require(await press("LibraryDeleteSelected"), "confirmation before library switch")
            await wait("switch-race confirmation") { window.attachedSheet != nil }
            let oldRoot = NoteStore.shared.root
            let otherCandidate = base.appendingPathComponent("notes-other", isDirectory: true)
            try FileManager.default.createDirectory(at: otherCandidate, withIntermediateDirectories: true)
            let otherRoot = try NoteStore.prepareDirectory(otherCandidate)
            try Data("第二个隔离库的同名文件".utf8).write(to: otherRoot.appendingPathComponent("验收-005.md"))
            NoteStore.shared.flush()
            NoteStore.shared.activateDirectory(otherRoot)
            library.reloadNotes()
            clickSheetButton("删除 1 篇")
            await wait("switch-race deletion finishes") { !model.isDeleting }
            require(FileManager.default.fileExists(atPath: oldRoot.appendingPathComponent("验收-005.md").path)
                    && FileManager.default.fileExists(atPath: otherRoot.appendingPathComponent("验收-005.md").path),
                    "library switch prevents deletion in either library")
            require(model.batchSelection.ids.isEmpty && !model.batchSelection.isSelecting, "switching libraries resets selection")
            if window.attachedSheet != nil { clickSheetButton("好") }
            NoteStore.shared.activateDirectory(oldRoot)
            library.reloadNotes()
            model.query = ""
            await pause(0.2)
            await screenshot("06-final-library")
            print("PASS isolated native interaction suite complete; screenshots at \(base.path)/screenshots")
            fflush(stdout)
            exit(0)
        } catch { fail(error.localizedDescription) }
    }

    static func geometry(_ manager: NoteWindowManager) async throws {
        guard let screen = NSScreen.main else { fail("main display") }
        let v = screen.visibleFrame
        let partial = NSRect(x: v.maxX - 260, y: (v.midY - 170).rounded(), width: 640, height: 340)
        NoteStore.shared.saveFrame(partial, for: "验收-010")
        guard let panel = manager.open("验收-010", focus: false, createIfMissing: false) else { fail("geometry fixture") }
        print("GEOMETRY restored=\(NSStringFromRect(panel.frame)) expected=\(NSStringFromRect(partial))")
        require(panel.frame == partial, "restoration retains partial right overflow")
        for source: WindowFrameInteraction.MoveSource in [.titlebar, .editorBlank] {
            let start = CGPoint(x: panel.frame.minX + 80, y: panel.frame.maxY - 15)
            let end = CGPoint(x: start.x + 30, y: start.y)
            manager.beginFrameMove(panel, source: source, at: start)
            require(manager.updateFrameMove(to: end), "track \(source) drag")
            manager.finishFrameMove(at: end)
            require(panel.frame.minX == partial.minX + 30 && panel.frame.maxX > v.maxX,
                    "\(source) release stays partly outside right screen")
            require(NoteStore.shared.loadFrame(for: "验收-010") == panel.frameForPersistence, "offscreen frame queued for persistence")
            panel.setFrame(partial, display: true)
        }
        panel.setFrame(partial, display: true)
        let cancelStart = CGPoint(x: partial.minX + 80, y: partial.maxY - 15)
        manager.beginFrameMove(panel, source: .titlebar, at: cancelStart)
        _ = manager.updateFrameMove(to: CGPoint(x: cancelStart.x + 15, y: cancelStart.y))
        require(manager.cancelFrameInteraction(for: panel) && panel.frame == partial, "cancel restores accepted offscreen frame")
        manager.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: panel))
        let resized = NSRect(x: partial.minX, y: partial.minY, width: 700, height: 380)
        panel.setFrame(resized, display: true)
        manager.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        require(panel.frame == resized, "resize retains overflow and requested dimensions")
        panel.setFrame(partial, display: true)
        let start = CGPoint(x: partial.minX + 70, y: partial.maxY - 15)
        manager.beginFrameMove(panel, source: .titlebar, at: start)
        _ = manager.updateFrameMove(to: CGPoint(x: start.x - 180, y: start.y))
        manager.finishFrameMove(at: CGPoint(x: start.x - 180, y: start.y))
        require(panel.frame.minX == partial.minX - 180, "visible titlebar can drag window back")
        manager.beginFrameMove(panel, source: .titlebar, at: start)
        _ = manager.updateFrameMove(to: CGPoint(x: start.x + 10000, y: start.y))
        manager.finishFrameMove(at: CGPoint(x: start.x + 10000, y: start.y))
        require(panel.frame.minX == v.maxX - 220, "far-right release leaves 220pt reachable titlebar")
        let stored = panel.frameForPersistence
        manager.close("验收-010")
        guard let reopened = manager.open("验收-010", focus: false, createIfMissing: false) else { fail("reopen geometry fixture") }
        require(reopened.frame == stored, "close and reopen preserves accepted offscreen frame")
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        require(reopened.frame == stored, "screen parameter refresh does not pull reachable window inward")
        reopened.setCollapsed(true)
        require(reopened.frame.minX == stored.minX && reopened.frame.height == 30, "collapse retains horizontal position")
        reopened.setCollapsed(false)
        require(reopened.frame == stored, "expand retains position and size")
        require(reopened.isPinnedOnTop && reopened.level == Settings.shared.panelLevel.level && !reopened.hidesOnDeactivate,
                "floating level and deactivation behavior preserved")
        print("PASS native geometry screen=\(NSStringFromRect(v)) final=\(NSStringFromRect(reopened.frame))")
        try NSStringFromRect(reopened.frame).write(to: base.appendingPathComponent("geometry-frame.txt"), atomically: true, encoding: .utf8)
        NoteStore.shared.flushFrameSaves()
        UserDefaults.standard.synchronize()
        manager.close("验收-010")
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    static func wait(_ label: String, timeout: Double = 8, until: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !until() && Date() < deadline { await pause(0.04) }
        require(until(), label)
    }
    static func require(_ condition: Bool, _ label: String) { if !condition { fail(label) }; print("PASS " + label); fflush(stdout) }
    static func fail(_ label: String) -> Never { print("FAIL " + label); fflush(stdout); exit(3) }

    static func objects(_ root: NSObject) -> [NSObject] {
        var seen: Set<ObjectIdentifier> = []
        func visit(_ node: NSObject) -> [NSObject] {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return [] }
            var descendants: [NSObject] = (node as? NSView)?.subviews ?? []
            if let children = get(node, "accessibilityChildren") as? [NSObject] { descendants += children }
            return [node] + descendants.flatMap { visit($0) }
        }
        return visit(root)
    }
    static func get(_ node: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        return node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
    }
    // Test-only non-interactive layout probes supply the live native coordinates.
    // The events still travel through the actual SwiftUI button and window.
    static func press(_ identifier: String) async -> Bool {
        await pause(0.1)
        guard let probe = LibraryLayoutProbe.views[identifier]?.value, window.contentView != nil,
              probe.window === window else { return false }
        let point = probe.convert(CGPoint(x: probe.bounds.midX, y: probe.bounds.midY), to: nil)
        print("CLICK \(identifier) \(point)")
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { return false }
        window.makeKeyAndOrderFront(nil)
        // Dispatch one down/up pair through the normal application queue. Mixing
        // queued mouse-up with direct window delivery can race SwiftUI tracking,
        // and direct delivery bypasses the production gutter event monitor.
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        await pause(0.1)
        return true
    }
    static func sheetText() -> String {
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { return "" }
        return objects(content).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n")
    }
    static func clickSheetButton(_ title: String) {
        guard let content = window.attachedSheet?.contentView,
              let button = objects(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { fail("sheet button \(title)") }
        button.performClick(nil)
    }
    static func screenshot(_ name: String) async {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        if let sheet = window.attachedSheet?.contentView,
           let sheetBitmap = sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds) {
            sheet.cacheDisplay(in: sheet.bounds, to: sheetBitmap)
            if let png = sheetBitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: base.appendingPathComponent("screenshots/\(name)-sheet.png"))
            }
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let png = bitmap.representation(using: .png, properties: [:]) {
            try? png.write(to: base.appendingPathComponent("screenshots/\(name).png"))
        }
    }
}

// Added only to the disposable copy by prepare-interaction-review.py.
struct LibraryLayoutProbe: NSViewRepresentable {
    final class WeakView { weak var value: NSView?; init(_ value: NSView) { self.value = value } }
    final class Probe: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    static var views: [String: WeakView] = [:]
    let id: String
    func makeNSView(context: Context) -> NSView {
        let view = Probe()
        Self.views[id] = WeakView(view)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { Self.views[id] = WeakView(view) }
}
