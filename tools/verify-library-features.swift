// Native, synthetic-only acceptance for directory pins, local thumbnails,
// keyboard preview and grouped WAL deletion undo. Never compile into release.
import AppKit
import WebKit
import CryptoKit

@MainActor
enum LibraryFeaturesCheck {
    static var base: URL { LibraryInteractionCheck.base }
    static var library: NoteLibraryWindow { .shared }
    static var model: NoteLibraryModel { library.model }
    static var window: NSWindow { library.window! }
    static let pinA = "山间慢行"
    static let pinB = "窗边的光"
    static var root: URL { NoteStore.shared.root }
    static var undo: LibraryDeletionUndo { .shared }

    static func run() async {
        do {
            require(Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.interactionreview.") == true
                && root.resolvingSymlinksInPath() == base.appendingPathComponent("notes").resolvingSymlinksInPath(), "features fixture isolation")
            if CommandLine.arguments.contains("--features-restart") {
                library.show(openToday: {})
                await wait("restart pin list loaded") { model.loaded }
                require(model.pinnedIDs == [pinA, pinB], "two directory pins persist across process restart")
                require(Set(model.visibleNotes.prefix(2).map(\.id)) == [pinA, pinB], "restart sorting keeps pins first")
                model.togglePin(model.visibleNotes.first { $0.id == pinB }!)
                require(model.pinnedIDs == [pinA], "cancel directory pin removes only target")
                print("PASS features restart and unpin")
                exit(0)
            }
            for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where file.pathExtension == "md" { try FileManager.default.removeItem(at: file) }
            try createImage("山间 光.png", theme: "20-mist-mountains")
            try createImage("绿叶.png", theme: "21-sage-leaves")
            try Data("broken image".utf8).write(to: NoteStore.shared.attachmentsDir.appendingPathComponent("损坏.png"))
            let samples = [
                ("山间计划", "# 山间计划\n沿溪流散步，记得带相机。\n![晨雾](<attachments/山间 光.png>)"),
                (pinB, "# 窗边的光\n读完这一章，再泡一杯茶。\n![共享](attachments/山间%20光.png)"),
                ("纯文字", "# 纯文字\n让生活留一点空白。"),
                ("图片札记", "![先坏图](attachments/损坏.png)\n![远程](https://example.invalid/remote.png)\n![有效](attachments/绿叶.png)\n![第二张](attachments/山间%20光.png)"),
                ("缺失图片", "![不存在](attachments/missing.png)\n图片稍后补上。")
            ]
            for (index, sample) in samples.enumerated() {
                try Data(sample.1.utf8).write(to: NoteStore.shared.url(for: sample.0))
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 60))], ofItemAtPath: NoteStore.shared.url(for: sample.0).path)
            }
            library.show(openToday: {})
            window.setContentSize(NSSize(width: 680, height: 480))
            await wait("five feature fixtures loaded") { model.loaded && model.notes.count == 5 }
            await pause()
            let originalFiles = try snapshot()
            let panelLevel = Settings.shared.panelLevel
            model.togglePin(model.notes.first { $0.id == "山间计划" }!)
            model.togglePin(model.notes.first { $0.id == pinB }!)
            model.sort = .name
            require(Set(model.visibleNotes.prefix(2).map(\.id)) == ["山间计划", pinB], "name sort groups exactly two pins first")
            model.sort = .modified
            require(model.visibleNotes.prefix(2).map(\.id) == [pinB, "山间计划"], "modified sort remains ordered inside pinned group")
            model.query = "纯文字"
            require(model.visibleNotes.map(\.id) == ["纯文字"], "nonmatching pinned notes never bypass search")
            model.query = ""
            require(try snapshot() == originalFiles, "pin and sorting preserve every byte and modification date")
            require(Settings.shared.panelLevel == panelLevel && NoteWindowManager.shared.openCount == 0, "directory pins do not change floating window levels or create notes")
            _ = try NoteStore.shared.rename("山间计划", to: pinA)
            library.reloadNotes()
            await wait("renamed pinned row loaded") { model.pinnedIDs.contains(pinA) && !model.pinnedIDs.contains("山间计划") }
            require(model.pinnedIDs == [pinA, pinB], "rename preserves stable directory pin identity")
            await wait("actual thumbnail views render at 38pt") {
                [pinA, pinB, "图片札记"].allSatisfy { id in
                    guard let view = LibraryLayoutProbe.views["LibraryThumbnail." + id]?.value else { return false }
                    return view.bounds.width >= 36 && view.bounds.height >= 36
                }
            }
            await screenshot("30-pins-and-thumbnails")

            let first = await LibraryThumbnailCache.shared.image(markdown: samples[0].1, root: root)
            require(first?.filename == "山间 光.png", "Chinese and spaced angle-bracket image path resolves locally")
            let encoded = await LibraryThumbnailCache.shared.image(markdown: samples[1].1, root: root)
            require(encoded?.filename == first?.filename, "percent encoded spaces use existing attachment rules")
            let fallback = await LibraryThumbnailCache.shared.image(markdown: samples[3].1, root: root)
            require(fallback?.filename == "绿叶.png", "first valid local image wins after corrupt and remote candidates")
            require(await LibraryThumbnailCache.shared.image(markdown: samples[2].1, root: root) == nil, "text rows do not allocate image placeholders")
            require(await LibraryThumbnailCache.shared.image(markdown: samples[4].1, root: root) == nil, "missing images fail safely")
            let outside = base.appendingPathComponent("outside.png")
            try Data(contentsOf: NoteStore.shared.attachmentsDir.appendingPathComponent("绿叶.png")).write(to: outside)
            let symlink = NoteStore.shared.attachmentsDir.appendingPathComponent("outside.png")
            try? FileManager.default.removeItem(at: symlink)
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)
            for bad in ["![x](attachments/../outside.png)", "![x](file:///tmp/outside.png)", "![x](https://example.invalid/attachments/outside.png)", "![x](attachments/outside.png)"] {
                require(await LibraryThumbnailCache.shared.image(markdown: bad, root: root) == nil, "external, traversal and symlink images are rejected")
            }
            try FileManager.default.removeItem(at: symlink)
            let watcher = NoteWatcher(path: root.path)
            require(watcher.start { _ in library.reloadNotes() }, "isolated attachment watcher starts")
            let beforeRevision = model.contentRevision
            try createImage("山间 光.png", theme: "19-wheat-paper")
            let replaced = await LibraryThumbnailCache.shared.image(markdown: samples[0].1, root: root)
            require(replaced?.fingerprint != first?.fingerprint && replaced?.image.tiffRepresentation != first?.image.tiffRepresentation, "same-path replacement invalidates cached pixels")
            await wait("attachment-only replacement refreshes visible thumbnail tasks") { model.contentRevision > beforeRevision }
            watcher.stop()
            let originalRoot = root
            let other = base.appendingPathComponent("feature-other-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: other.appendingPathComponent("attachments"), withIntermediateDirectories: true)
            try Data("# 同名的独立笔记\n![独立图片](<attachments/山间 光.png>)".utf8).write(to: other.appendingPathComponent(pinA + ".md"))
            try Data(contentsOf: originalRoot.appendingPathComponent("attachments/绿叶.png")).write(to: other.appendingPathComponent("attachments/山间 光.png"))
            NoteStore.shared.activateDirectory(try NoteStore.prepareDirectory(other))
            library.reloadNotes()
            await wait("other library pin state loaded") { model.loaded && model.notes.count == 1 }
            require(model.pinnedIDs.isEmpty, "same filename in another library does not inherit pin")
            let otherImage = await LibraryThumbnailCache.shared.image(markdown: samples[0].1, root: root)
            require(otherImage?.fingerprint != replaced?.fingerprint && otherImage?.image.tiffRepresentation != replaced?.image.tiffRepresentation, "thumbnail cache never crosses library identity")
            model.togglePin(model.notes[0])
            NoteStore.shared.activateDirectory(originalRoot)
            library.reloadNotes()
            await wait("original library pins restored") { model.loaded && model.notes.count == 5 && model.pinnedIDs == [pinA, pinB] }
            require(model.visibleNotes.count == Set(model.visibleNotes.map(\.id)).count, "pins and switching do not duplicate rows")

            model.sort = .name
            let privateBeforePreview = try privateStateHashes()
            model.preview("纯文字")
            await pause()
            require(try privateStateHashes() == privateBeforePreview, "preview of an unregistered note does not write private identity or recovery files")
            model.preview(nil)
            let beforePreview = try snapshot()
            require(await LibraryInteractionCheck.press("LibrarySearch"), "focus actual search input")
            sendKey(125, "\u{f701}")
            await pause()
            let firstID = model.visibleNotes[0].id
            require(model.selection == firstID, "Down transfers search to current list row")
            print("KEY responder after Down: " + String(describing: type(of: window.firstResponder!)))
            require(window.firstResponder is LibraryKeyboardTarget.Target, "list owns explicit native keyboard responder")
            sendKey(49, " ")
            await pause()
            require(model.previewedID == firstID && NoteWindowManager.shared.openCount == 0, "Space opens read-only preview without a floating note")
            await screenshot("31-space-preview")
            sendKey(125, "\u{f701}")
            await pause()
            require(model.previewedID == model.visibleNotes[1].id && model.selection == model.previewedID, "Down browses next read-only preview")
            sendKey(126, "\u{f700}")
            await pause()
            require(model.previewedID == firstID, "Up browses previous read-only preview")
            sendKey(49, " ")
            await pause()
            require(model.previewedID == nil && model.selection == firstID, "Space closes preview and preserves current row")
            sendKey(49, " ")
            await pause()
            sendKey(53, "\u{1b}")
            await pause()
            require(model.previewedID == nil, "Escape closes preview")
            require(try snapshot() == beforePreview, "preview navigation does not change bytes or mtimes")
            require(!LibraryInteractionCheck.objects(window.contentView!).contains { $0 is WKWebView }, "preview never creates a web view or loads remote content")
            require(await LibraryInteractionCheck.press("LibrarySearch"), "return focus to search")
            sendKey(0, "a")
            sendKey(49, " ")
            sendKey(11, "b")
            await pause()
            require(model.query.contains(" ") && model.previewedID == nil, "spaces entered in search remain text input")
            if let editor = window.firstResponder as? NSTextView {
                editor.setMarkedText("拼音", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                let selectedBeforeIME = model.selection
                sendKey(125, "\u{f701}")
                require(model.selection == selectedBeforeIME && model.previewedID == nil, "marked-text candidate navigation is not intercepted")
                editor.unmarkText()
            } else { LibraryInteractionCheck.fail("native search field editor") }
            model.query = ""
            window.makeFirstResponder(nil)
            let focusButton = NSButton(title: "隔离焦点按钮", target: nil, action: nil)
            focusButton.frame = NSRect(x: 5, y: 5, width: 90, height: 24)
            window.contentView!.addSubview(focusButton)
            require(window.makeFirstResponder(focusButton), "focus native button outside list responder")
            sendKey(49, " ")
            await pause()
            require(model.previewedID == nil && window.firstResponder === focusButton, "button Space is not intercepted by preview")
            window.makeFirstResponder(nil)
            focusButton.removeFromSuperview()
            await pause()
            model.preview(firstID)
            model.query = "不存在的筛选"
            require(model.previewedID == nil, "filtering away preview target clears old content")
            model.query = ""
            model.batchSelection.begin()
            sendKey(49, " ")
            await pause()
            require(model.previewedID == nil, "Space cannot preview during selection mode")
            model.batchSelection.cancel()
            require(await LibraryInteractionCheck.press("LibrarySearch"), "focus search before Return open")
            sendKey(125, "\u{f701}")
            await pause()
            sendKey(49, " ")
            await pause()
            sendKey(36, "\r")
            await wait("Return opens currently previewed note") { NoteWindowManager.shared.panel(for: firstID) != nil }
            require(model.previewedID == nil, "Return dismisses read-only preview")
            NoteWindowManager.shared.close(firstID)
            window.makeKeyAndOrderFront(nil)

            // Single-note context action keeps its existing confirmation and WAL.
            let baseline = try snapshot()
            let baselineAttachments = try attachmentHashes()
            let identity = NoteStore.shared.appearanceIdentity(for: pinA)!
            NoteActionRouter.shared.perform(.trash, for: identity, anchor: window.contentView!, rect: NSRect(x: 150, y: 150, width: 1, height: 1))
            await wait("single delete confirmation appears") { window.attachedSheet != nil }
            LibraryInteractionCheck.clickSheetButton("取消")
            await wait("single delete cancellation completes") { window.attachedSheet == nil }
            require(try snapshot() == baseline, "single deletion cancellation preserves original files")
            NoteActionRouter.shared.perform(.trash, for: identity, anchor: window.contentView!, rect: NSRect(x: 150, y: 150, width: 1, height: 1))
            await wait("single delete confirmation appears again") { window.attachedSheet != nil }
            LibraryInteractionCheck.clickSheetButton("移入废纸篓")
            await wait("single delete records exact success") { undo.latest?.items.count == 1 && !FileManager.default.fileExists(atPath: NoteStore.shared.url(for: pinA).path) }
            await pause()
            await screenshot("32-single-delete-undo")
            require(await LibraryInteractionCheck.press("LibraryUndoDeletion"), "click actual single deletion undo banner")
            await wait("single undo completes") { !undo.isUndoing && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: pinA).path) }
            require(try contentHashes() == baseline.mapValues(\.hash), "single undo restores exact original note bytes")
            await wait("restored pin visible") { model.pinnedIDs.contains(pinA) }
            require(try attachmentHashes() == baselineAttachments, "single undo preserves shared attachments exactly")

            // Batch successes and failures form one batch, using the real controls.
            guard let opened = NoteWindowManager.shared.open(pinB, focus: false, createIfMissing: false) else { LibraryInteractionCheck.fail("open latest edit fixture") }
            await wait("latest edit fixture ready") { opened.editorView?.hasLoadedDocumentForPresentation == true }
            let inserted = await withCheckedContinuation { continuation in
                opened.editorView!.evaluate("(() => { document.querySelector('.bn-editor').focus(); return document.execCommand('insertText', false, 'LATEST_SYNTHETIC_EDIT'); })()") { continuation.resume(returning: $0 as? Bool == true) }
            }
            require(inserted, "opened editor has actual latest edit before deletion")
            NoteWindowManager.shared.notesInOperation.insert("纯文字")
            await deleteBatch([pinA, pinB, "纯文字"])
            require(undo.latest?.items.count == 2 && model.batchSelection.ids == ["纯文字"], "batch banner counts only two successes and retains failed selection")
            if window.attachedSheet != nil { LibraryInteractionCheck.clickSheetButton("好") }
            NoteWindowManager.shared.notesInOperation.remove("纯文字")
            model.batchSelection.cancel()
            require(await LibraryInteractionCheck.press("LibraryUndoDeletion"), "click batch undo banner")
            await wait("mixed batch undo completes") { !undo.isUndoing && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: pinA).path) && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: pinB).path) }
            require(NoteStore.shared.load(pinB).contains("LATEST_SYNTHETIC_EDIT"), "batch undo restores the latest unsaved editor content")
            require(try attachmentHashes() == baselineAttachments, "batch undo does not delete or rewrite shared attachments")
            require(FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "纯文字").path), "failed deletion is preserved by undo")

            await deleteBatch([pinA])
            let firstBatch = undo.latest!.id
            await deleteBatch(["纯文字"])
            let secondBatch = undo.latest!.id
            require(firstBatch != secondBatch, "consecutive deletes create distinct batch identities")
            undo.undoLatest()
            undo.undoLatest()
            await wait("latest batch undo completes once") { !undo.isUndoing && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "纯文字").path) }
            require(!FileManager.default.fileExists(atPath: NoteStore.shared.url(for: pinA).path) && undo.latest?.id == firstBatch, "latest undo does not merge older batch or duplicate rapid clicks")
            undo.undoLatest()
            await wait("older batch undo remains available") { !undo.isUndoing && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: pinA).path) }

            let beforeConflict = NoteStore.shared.load(pinA)
            await deleteBatch([pinA])
            let conflictBatch = undo.latest!
            let replacement = Data("独立的新同名文件，不得覆盖。".utf8)
            try replacement.write(to: NoteStore.shared.url(for: pinA))
            var conflictOutcome: (Int, Int)?
            undo.undoLatest { conflictOutcome = ($0, $1) }
            await wait("same-name conflict undo finishes safely") { !undo.isUndoing && conflictOutcome != nil }
            let replacementAfterUndo = try Data(contentsOf: NoteStore.shared.url(for: pinA))
            require(conflictOutcome!.0 == 0 && conflictOutcome!.1 == 1 && replacementAfterUndo == replacement,
                    "same-name conflict is skipped explicitly without overwriting new file")
            let recovery = try LibraryOperations.shared.ready().history().first { $0.operationID == conflictBatch.items[0].record.operationID }
            require(recovery?.status == .committed && recovery?.operation.changes.first?.before == Data(beforeConflict.utf8), "conflict keeps original content recoverable in persistent history")
            let conflictFiles = try contentHashes()
            undo.undoLatest()
            await pause()
            require(try contentHashes() == conflictFiles, "repeat undo cannot create conflict copies or overwrite replacements")
            // Explicitly remove only this synthetic replacement, then use the
            // persistent safe undo chain to restore the original fixture.
            try FileManager.default.removeItem(at: NoteStore.shared.url(for: pinA))
            var recovered = false
            LibraryOperations.shared.undo(conflictBatch.items[0].record.operationID, expectedLibraryID: conflictBatch.libraryID, completion: { result in recovered = (try? result.get()) != nil })
            await wait("conflict remains recoverable after replacement is removed") { recovered }
            await wait("conflict recovered row reloaded") { model.notes.contains { $0.id == pinA } }
            model.refreshPins()
            if !model.pinnedIDs.contains(pinA) { model.togglePin(model.visibleNotes.first { $0.id == pinA }!) }
            if !model.pinnedIDs.contains(pinB) { model.togglePin(model.visibleNotes.first { $0.id == pinB }!) }

            await deleteBatch(["纯文字"])
            let heldBatch = undo.latest!
            NoteStore.shared.activateDirectory(try NoteStore.prepareDirectory(other))
            library.reloadNotes()
            await wait("library switch clears current undo banner") { model.loaded && undo.latest == nil }
            let otherBefore = try contentHashes()
            undo.undoLatest()
            await pause()
            require(try contentHashes() == otherBefore && undo.batches.contains { $0.id == heldBatch.id }, "undo in another library cannot write or consume original batch")
            NoteStore.shared.activateDirectory(originalRoot)
            library.reloadNotes()
            await wait("returning library restores exact pending batch") { model.loaded && undo.latest?.id == heldBatch.id }
            undo.undoLatest()
            await wait("pending original library undo succeeds") { !undo.isUndoing && FileManager.default.fileExists(atPath: NoteStore.shared.url(for: "纯文字").path) }
            require(try attachmentHashes() == baselineAttachments, "all undo scenarios preserve attachment SHA-256")
            for index in 0..<120 {
                try Data("# 图片滚动夹具 \(index)\n![本地](attachments/绿叶.png)".utf8).write(to: NoteStore.shared.url(for: String(format: "滚动-%03d", index)))
            }
            library.reloadNotes()
            await wait("125 rows for rapid thumbnail scroll") { model.notes.count == 125 }
            await pause()
            guard let scroller = LibraryInteractionCheck.objects(window.contentView!).compactMap({ $0 as? NSScrollView }).first(where: { $0.bounds.height > 200 }), let document = scroller.documentView else { LibraryInteractionCheck.fail("rapid-scroll native clip view") }
            var longestTurn = 0.0
            for step in 0..<36 {
                let started = ProcessInfo.processInfo.systemUptime
                let extent = max(0, document.bounds.height - scroller.contentView.bounds.height)
                let fraction = CGFloat(step % 12) / 11
                scroller.contentView.scroll(to: NSPoint(x: 0, y: extent * (step < 18 ? fraction : 1 - fraction)))
                scroller.reflectScrolledClipView(scroller.contentView)
                await pause(0.02)
                longestTurn = max(longestTurn, ProcessInfo.processInfo.systemUptime - started)
            }
            print("MEASURE rapid thumbnail scroll longest main run-loop turn: \(longestTurn) seconds")
            require(longestTurn < 0.5, "rapid native scrolling remains responsive while thumbnails load")
            scroller.contentView.scroll(to: .zero)
            scroller.reflectScrolledClipView(scroller.contentView)
            await pause()
            window.setContentSize(NSSize(width: 490, height: 480))
            await pause()
            await screenshot("33-features-490")
            window.appearance = NSAppearance(named: .darkAqua)
            await pause()
            await screenshot("34-features-dark-490")
            window.appearance = NSAppearance(named: .aqua)
            print("PASS directory pins, local thumbnails, keyboard preview, isolated batch deletion undo and persistent conflict recovery")
            fflush(stdout)
            exit(0)
        } catch { LibraryInteractionCheck.fail(error.localizedDescription) }
    }

    struct Fingerprint: Equatable { let hash: String; let modified: Date }
    static func snapshot() throws -> [String: Fingerprint] {
        var result: [String: Fingerprint] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) where file.pathExtension == "md" {
            result[file.lastPathComponent] = Fingerprint(hash: hash(try Data(contentsOf: file)), modified: try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!)
        }
        return result
    }
    static func privateStateHashes() throws -> [String: String] {
        var result: [String: String] = [:]
        for name in ["appearance", "reversible", "edge-tabs"] {
            let directory = base.appendingPathComponent(name)
            if let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) {
                for case let file as URL in files where (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                    result[file.path] = hash(try Data(contentsOf: file))
                }
            }
        }
        return result
    }
    static func contentHashes() throws -> [String: String] { try snapshot().mapValues(\.hash) }
    static func attachmentHashes() throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: NoteStore.shared.attachmentsDir, includingPropertiesForKeys: nil).filter { !$0.hasDirectoryPath }.map { ($0.lastPathComponent, hash(try Data(contentsOf: $0))) })
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func createImage(_ name: String, theme: String) throws {
        try FileManager.default.createDirectory(at: NoteStore.shared.attachmentsDir, withIntermediateDirectories: true)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 360, pixelsHigh: 240, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        PaperThemes.draw(theme, dark: false, in: NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext, size: CGSize(width: 360, height: 240))
        let cg = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
        cg.setFillColor((theme == "20-mist-mountains" ? NSColor.systemBlue : theme == "21-sage-leaves" ? NSColor.systemGreen : NSColor.systemOrange).withAlphaComponent(0.65).cgColor)
        cg.move(to: CGPoint(x: 80, y: 30)); cg.addLine(to: CGPoint(x: 180, y: 180)); cg.addLine(to: CGPoint(x: 290, y: 30)); cg.closePath(); cg.fillPath()
        cg.setFillColor(NSColor.white.withAlphaComponent(0.8).cgColor)
        cg.fillEllipse(in: CGRect(x: 220, y: 160, width: 35, height: 35))
        try bitmap.representation(using: .png, properties: [:])!.write(to: NoteStore.shared.attachmentsDir.appendingPathComponent(name), options: .atomic)
    }
    static func deleteBatch(_ ids: [String]) async {
        window.makeKeyAndOrderFront(nil)
        model.query = ""
        model.batchSelection.cancel()
        model.batchSelection.begin()
        for id in ids { model.batchSelection.toggle(id) }
        await pause()
        require(await LibraryInteractionCheck.press("LibraryDeleteSelected"), "press actual batch delete control")
        await wait("batch confirmation exact count") { window.attachedSheet != nil }
        require(LibraryInteractionCheck.sheetText().contains("\(ids.count) 篇"), "confirmation uses current exact selection count")
        LibraryInteractionCheck.clickSheetButton("删除 \(ids.count) 篇")
        await wait("batch completes") { !model.isDeleting }
        await pause()
    }
    static func sendKey(_ code: UInt16, _ characters: String) { LibraryDesignCheck.sendKey(code: code, characters: characters) }
    static func screenshot(_ name: String) async { await LibraryInteractionCheck.screenshot(name) }
    static func pause(_ seconds: Double = 0.3) async { await LibraryInteractionCheck.pause(seconds) }
    static func wait(_ name: String, until: () -> Bool) async { await LibraryInteractionCheck.wait(name, timeout: 12, until: until) }
    static func require(_ value: Bool, _ name: String) { LibraryInteractionCheck.require(value, name) }
}
