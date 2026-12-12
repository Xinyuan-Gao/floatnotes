// Compiled only in the disposable review app. All mouse events below go through
// the application's event queue, including its production local event monitor.
import AppKit

@MainActor
enum LibraryDragSelectionCheck {
    static var library: NoteLibraryWindow { .shared }
    static var model: NoteLibraryModel { library.model }
    static var window: NSWindow { library.window! }
    static var base: URL { LibraryInteractionCheck.base }
    static let order = (0..<160).map { String(format: "拖选-%03d", $0) }
    static var scroll: NSScrollView!

    static func run() async {
        do {
            require(Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.interactionreview.") == true
                && NoteStore.shared.root.resolvingSymlinksInPath() == base.appendingPathComponent("notes").resolvingSymlinksInPath(), "drag fixture isolation")
            for url in try FileManager.default.contentsOfDirectory(at: NoteStore.shared.root, includingPropertiesForKeys: nil) where url.pathExtension == "md" {
                try FileManager.default.removeItem(at: url)
            }
            var bytes: [String: Data] = [:]
            for id in order {
                let data = Data("# \(id)\n仅供隔离拖选验收，无用户内容。".utf8)
                try data.write(to: NoteStore.shared.url(for: id))
                bytes[id] = data
            }
            library.show(openToday: {})
            model.sort = .name
            window.setContentSize(NSSize(width: 680, height: 460))
            await wait("160 drag fixtures loaded") { model.loaded && model.visibleNotes.count == 160 }
            await pause()
            await wait("native scroll view is attached") {
                LibraryInteractionCheck.objects(window.contentView!).contains { ($0 as? NSScrollView)?.documentView != nil }
            }
            scroll = LibraryInteractionCheck.objects(window.contentView!).compactMap { $0 as? NSScrollView }.first { $0.documentView != nil && $0.bounds.height > 200 }
            guard let doc = scroll?.documentView else { LibraryInteractionCheck.fail("native scroll ancestor") }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.minY : max(doc.bounds.minY, doc.bounds.maxY - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            await wait("first drag row attached to native scroll view") {
                LibraryLayoutProbe.views["LibraryNote." + order[0]]?.value?.enclosingScrollView === scroll
            }
            require(await LibraryInteractionCheck.press("LibraryBeginSelection"), "enter selection through actual control")
            await pause()
            require(model.batchSelection.isSelecting, "selection control changed model")
            await mouse(.leftMouseDown, at: point(0))
            require(model.batchSelection.isDragging && model.batchSelection.ids == [order[0]], "checkbox mouse down toggles first row once")
            let unchangedQuery = model.query
            model.query = unchangedQuery
            require(model.batchSelection.isDragging, "unchanged search commit preserves active drag")
            await mouse(.leftMouseDragged, at: point(4))
            require(model.batchSelection.ids == Set(order[0...4]), "fast mouse jump includes every intermediate row")
            await mouse(.leftMouseDragged, at: point(1))
            require(model.batchSelection.ids == Set(order[0...1]), "returning upward shrinks range to snapshot")
            await mouse(.leftMouseUp, at: point(1))
            require(!model.batchSelection.isDragging && model.batchSelection.ids == Set(order[0...1]), "release keeps result without second toggle")
            await mouse(.leftMouseDown, at: point(0))
            await mouse(.leftMouseUp, at: point(0))
            require(model.batchSelection.ids == [order[1]], "single checkbox click toggles exactly once")

            await reset()
            let beforeHeldClick = scroll.contentView.bounds.origin
            await mouse(.leftMouseDown, at: point(5))
            await pause(0.5)
            require(model.batchSelection.ids == [order[5]] && scroll.contentView.bounds.origin == beforeHeldClick,
                    "holding an edge checkbox without dragging does not scroll or select extra rows")
            await mouse(.leftMouseUp, at: point(5))
            require(model.batchSelection.ids == [order[5]], "slow edge click toggles only once")

            await reset(selected: [2, 6])
            await mouse(.leftMouseDown, at: point(4))
            await mouse(.leftMouseDragged, at: point(0))
            require(model.batchSelection.ids == Set(order[0...4]).union([order[6]]), "upward range preserves selection outside range")
            await mouse(.leftMouseDragged, at: point(3))
            require(model.batchSelection.ids == [order[2], order[3], order[4], order[6]], "foldback restores mixed selected and unselected snapshot")
            await mouse(.leftMouseUp, at: point(3))
            await mouse(.leftMouseDown, at: point(2))
            await mouse(.leftMouseDragged, at: point(4))
            require(model.batchSelection.ids == [order[6]], "selected anchor continuously deselects range")
            await mouse(.leftMouseDragged, at: point(3))
            require(model.batchSelection.ids == [order[4], order[6]], "erase foldback restores original selection")
            await mouse(.leftMouseUp, at: point(3))
            await mouse(.leftMouseDown, at: point(1, gutter: false))
            await mouse(.leftMouseUp, at: point(1, gutter: false))
            require(model.batchSelection.ids == [order[1], order[4], order[6]] && !model.batchSelection.isDragging,
                    "whole-row click still selects without starting gutter drag")
            require(NoteWindowManager.shared.openCount == 0 && window.attachedSheet == nil, "drag and row clicks never open or delete notes")

            await reset()
            await mouse(.leftMouseDown, at: point(0))
            let viewport = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
            let bottom = NSPoint(x: point(0).x, y: viewport.minY + 2)
            await mouse(.leftMouseDragged, at: bottom)
            await wait("bottom edge scroll continues beyond initially rendered rows") { model.batchSelection.ids.count >= 22 }
            let expanded = model.batchSelection.ids.count
            require(model.batchSelection.ids == Set(order[0..<expanded]), "auto-scroll selection has no skipped rows")
            await mouse(.leftMouseDragged, at: NSPoint(x: bottom.x, y: viewport.maxY - 2))
            await wait("top edge scroll shrinks the range") { model.batchSelection.ids.count < expanded - 5 }
            await mouse(.leftMouseUp, at: NSPoint(x: bottom.x, y: viewport.maxY - 2))
            let stoppedOrigin = scroll.contentView.bounds.origin
            let stoppedSelection = model.batchSelection.ids
            await pause(0.5)
            require(scroll.contentView.bounds.origin == stoppedOrigin && model.batchSelection.ids == stoppedSelection, "release stops edge scrolling and selection timer")

            await reset()
            await mouse(.leftMouseDown, at: point(0))
            await mouse(.leftMouseDragged, at: point(3))
            model.query = "拖选-00"
            await pause()
            require(!model.batchSelection.isDragging && model.batchSelection.ids.isSubset(of: model.visibleIDs), "filter change ends drag within current results")
            await mouse(.leftMouseDragged, at: point(4))
            await mouse(.leftMouseUp, at: point(4))
            require(model.batchSelection.ids == Set(order[0...3]), "late drag events cannot extend a finished filtered selection")
            await reset()
            await mouse(.leftMouseDown, at: point(0))
            await mouse(.leftMouseDragged, at: point(4))
            let filteredBottom = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
            await mouse(.leftMouseDragged, at: NSPoint(x: point(0).x, y: filteredBottom.minY + 2))
            await wait("edge scrolling stays within filtered results") { model.batchSelection.ids.count == 10 }
            await mouse(.leftMouseUp, at: NSPoint(x: 36, y: filteredBottom.minY + 2))
            require(model.batchSelection.ids == model.visibleIDs, "filtered drag never selects hidden results")
            model.query = ""
            require(model.batchSelection.ids.count == 10, "clearing filter does not resurrect hidden drag selection")
            await reset()
            await mouse(.leftMouseDown, at: point(0))
            model.reload()
            await wait("reload finishes drag") { model.loaded && !model.batchSelection.isDragging }
            await mouse(.leftMouseUp, at: point(0))
            await reset()
            await mouse(.leftMouseDown, at: point(0))
            model.sort = .modified
            await pause()
            require(!model.batchSelection.isDragging, "sorting ends active range before order changes")
            model.sort = .name
            await reset()
            await mouse(.leftMouseDown, at: point(0))
            let other = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 180, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.makeKeyAndOrderFront(nil)
            await pause()
            require(!model.batchSelection.isDragging, "losing key window ends drag")
            other.close()
            window.makeKeyAndOrderFront(nil)
            await reset()
            await mouse(.leftMouseDown, at: point(0))
            require(await LibraryInteractionCheck.press("LibraryCancelSelection"), "cancel selection during drag")
            require(!model.batchSelection.isSelecting && !model.batchSelection.isDragging, "cancel stops drag and clears selection")

            await reset()
            await mouse(.leftMouseDown, at: point(0))
            await mouse(.leftMouseDragged, at: point(3))
            await mouse(.leftMouseUp, at: point(3))
            require(model.batchSelection.ids.count == 4, "four rows selected before delete")
            await pause()
            require(await LibraryInteractionCheck.press("LibraryDeleteSelected"), "click delete after drag")
            await wait("drag selection requires confirmation sheet") { window.attachedSheet != nil }
            require(LibraryInteractionCheck.sheetText().contains("4 篇"), "delete confirmation shows exact dragged count")
            LibraryInteractionCheck.clickSheetButton("取消")
            await wait("cancel delete after drag") { window.attachedSheet == nil && !model.isDeleting }
            for id in order { require(try Data(contentsOf: NoteStore.shared.url(for: id)) == bytes[id], "unchanged fixture " + id) }
            require(model.batchSelection.ids == Set(order[0...3]), "delete cancellation preserves selected range")
            model.batchSelection.cancel()
            await pause()
            let start = point(0)
            await mouse(.leftMouseDown, at: start)
            await mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - 4))
            await mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - 4))
            require(!model.batchSelection.isDragging, "ordinary mode does not capture checkbox drag")
            print("PASS native checkbox drag selection, reversal, fast jumps, both scroll edges, lifecycle and cancel-safe deletion")
            fflush(stdout)
            exit(0)
        } catch { LibraryInteractionCheck.fail(error.localizedDescription) }
    }
    static func reset(selected indices: [Int] = []) async {
        model.batchSelection.cancel()
        model.batchSelection.begin()
        for index in indices { model.batchSelection.toggle(order[index]) }
        if let doc = scroll.documentView {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.minY : max(doc.bounds.minY, doc.bounds.maxY - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        window.makeKeyAndOrderFront(nil)
        await pause()
    }
    static func point(_ index: Int, gutter: Bool = true) -> NSPoint {
        guard let view = LibraryLayoutProbe.views["LibraryNote." + order[index]]?.value else { LibraryInteractionCheck.fail("row probe " + order[index]) }
        let frame = view.convert(view.bounds, to: nil)
        return NSPoint(x: frame.minX + (gutter ? 22 : 140), y: frame.midY)
    }
    static func mouse(_ type: NSEvent.EventType, at point: NSPoint) async {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { LibraryInteractionCheck.fail("mouse event") }
        NSApp.postEvent(event, atStart: false)
        await pause(0.12)
    }
    static func pause(_ seconds: Double = 0.3) async { await LibraryInteractionCheck.pause(seconds) }
    static func wait(_ label: String, until: () -> Bool) async { await LibraryInteractionCheck.wait(label, timeout: 12, until: until) }
    static func require(_ value: Bool, _ label: String) { LibraryInteractionCheck.require(value, label) }
}
