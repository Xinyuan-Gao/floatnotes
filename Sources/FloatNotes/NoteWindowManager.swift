import AppKit
import os

/// 多笔记窗口管理：新建 / 打开 / 关闭 / 位置记忆 / 层级 / 全部收起 / 会话恢复。
final class NoteWindowManager: NSObject, NSWindowDelegate {

    static let shared = NoteWindowManager()
    static let didChange = Notification.Name("FloatNotesOpenWindowsDidChange")

    private var panels: [String: NotePanel] = [:]
    private var cascadeIndex = 0
    private(set) var hiddenAll = false
    private var notesInOperation: Set<String> = []
    private let noteOperations = DispatchGroup()
    private var savingBeforeQuit = false
    private(set) var isChangingNotesDirectory = false
    private var editorAIRequest = UUID()
    private var nameDialog: NoteNameDialog?
    private weak var interactionPanel: NotePanel?
    private var frameInteraction: WindowFrameInteraction?
    private let frameSignposter = OSSignposter(subsystem: "com.xy.floatnotes", category: "WindowGeometry")
    private var frameSignpost: OSSignpostIntervalState?
    private var frameReleaseWatch: Timer?
    private var frameReleaseObserved = false
    private var systemAppearanceObservation: NSKeyValueObservation?
    private var appearancePreview: (identity: NoteAppearanceIdentity, overrides: NoteAppearanceOverrides?, defaults: NoteAppearance.Defaults?)?

    var onLog: ((String) -> Void)?

    var openCount: Int { panels.count }
    var openIDs: [String] { Array(panels.keys) }

    override private init() {
        super.init()
        // 设置变化时实时生效
        NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applySettings()
        }
        let center = NotificationCenter.default
        center.addObserver(forName: Settings.noteAppearanceDefaultsDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshNoteAppearances()
        }
        center.addObserver(forName: NoteStore.appearanceDidChange, object: nil, queue: .main) { [weak self] note in
            if let identity = note.object as? NoteAppearanceIdentity {
                self?.refreshNoteAppearances(for: identity)
            }
        }
        systemAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshNoteAppearances() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.recoverFramesAfterScreenChange()
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didHideNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.cancelFrameInteraction()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                              object: nil, queue: .main) { [weak self] _ in
            self?.refreshNoteAppearances()
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.cancelFrameInteraction()
            }
        }
    }

    /// 当前置顶层级（由设置决定）
    var currentLevel: PanelLevel { Settings.shared.panelLevel }

    /// 保留焦点转到目录、钉图或其他 App 前最后活跃的笔记。
    private var recentNoteIDs: [String] = []
    var activeNoteID: String? { recentNoteIDs.last }

    private func markActive(_ id: String) {
        recentNoteIDs.removeAll { $0 == id }
        recentNoteIDs.append(id)
    }

    // MARK: - 打开

    @discardableResult
    func open(_ id: String, focus: Bool = true, prefill: String? = nil, createIfMissing: Bool = true,
              edgeFrame: NSRect? = nil) -> NotePanel? {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !isChangingNotesDirectory, !savingBeforeQuit else { return nil }
        let store = NoteStore.shared
        if !createIfMissing, !FileManager.default.isReadableFile(atPath: store.url(for: id).path) { return nil }
        if let existing = panels[id] {
            if existing.isInEdgePage, notesInOperation.contains(id) { return nil }
            if edgeFrame == nil { restoreVisibility() }
            if existing.isCollapsed { existing.setCollapsed(false) }
            if let edgeFrame {
                existing.setEdgePage(true)
                existing.setFrame(edgeFrame, display: true)
                rememberSession()
            } else if existing.isInEdgePage, !existing.isVisible {
                existing.setEdgePage(false)
                rememberSession()
            }
            existing.orderFrontRegardless()
            if focus { existing.makeKey() }
            return existing
        }

        // ★ 每个打开的笔记都必须有对应的磁盘文件。
        //
        // 之前只有 ⌥⌘N 会建文件，而「启动时自带的那个窗口」走的是另一条路：
        // 它没有文件、也进不了 restorableNotes，用户在里面打字后重启就没了，
        // 而自己新建的窗口一切正常 —— 表现出来就是「只有刚打开那个窗口存不住」。
        // 根子上是「有的窗口有文件、有的没有」这种不一致，这里一次性消灭掉：
        // 只要窗口开出来，磁盘上就一定有对应的 .md。
        if createIfMissing { store.touchNote(id) }
        // 用户可能在 WebKit 就绪前就关窗。先把预填内容加入待写队列。
        if let prefill { store.scheduleSave(id, markdown: prefill) }

        let frame = edgeFrame ?? Self.safeFrame(store.loadFrame(for: id) ?? defaultFrame())
        let panel = NotePanel(noteID: id, frame: frame, level: currentLevel)
        panel.setEdgePage(edgeFrame != nil)
        panel.noteAppearanceIdentity = store.appearanceIdentity(for: id)
        panel.setHasEdgeTab(panel.noteAppearanceIdentity.flatMap { EdgeTabs.shared.noteTab(for: $0) } != nil)
        panel.delegate = self

        let editor = WebEditorView(frame: .zero)
        editor.onLog = { [weak self] msg in self?.onLog?(msg) }
        editor.onReady = { [weak self, weak editor, weak panel] in
            guard let self, let editor, let panel, self.panels[panel.noteID] === panel else { return }
            // 磁盘上的相对附件路径由编辑器通过 floatnotes:// 加载。
            let currentID = panel.noteID
            let disk = store.loadForEditor(currentID)
            let markdown = (currentID == id ? prefill : nil) ?? disk
            editor.load(markdown: NoteStore.toEditorForm(markdown))
            editor.setTextStyles(Settings.shared.textStyles(for: currentID))
            self.applyNoteAppearance(to: panel)
            NotificationCenter.default.post(name: .floatNotesEditorReady, object: nil)
        }
        editor.onChange = { [weak self, weak panel] markdown in
            guard let panel, self?.panels[panel.noteID] === panel else { return }
            store.scheduleSave(panel.noteID, markdown: markdown)
        }
        editor.onTextStyleChange = { [weak self, weak panel] change in
            guard let panel, self?.panels[panel.noteID] === panel else { return }
            let currentID = panel.noteID
            let settings = Settings.shared
            switch change {
            case .update(let slot, let style):
                settings.changeTextStyle(for: currentID, slot: slot, using: style)
            case .reset(let slot):
                settings.resetTextStyle(for: currentID, slot: slot)
            case .promote:
                settings.promoteTextStyles(for: currentID)
            }
        }
        editor.onFormatBarRequest = { [weak panel] open in
            panel?.setFormatBarOpen(open)
        }
        editor.onAISelectionRequest = { [weak self, weak panel] request in
            if let panel { self?.askAIAboutSelection(request, in: panel) }
        }
        panel.onAIRequest = { [weak self, weak panel] command, anchor in
            if let panel { self?.askAIAboutNote(command, in: panel, anchor: anchor) }
        }
        panel.onRenameRequest = { [weak self, weak panel] in
            if let panel, let identity = panel.noteAppearanceIdentity {
                self?.promptRenameNote(panel.noteID, attachedTo: panel, identity: identity)
            }
        }
        editor.setAIEnabled(Settings.shared.aiEnabled)
        panel.attachEditor(editor)
        applyNoteAppearance(to: panel)

        panels[id] = panel
        markActive(id)
        panel.orderFrontRegardless()
        if focus { panel.makeKey() }

        rememberSession()
        notifyChanged()
        onLog?("[window] 新建窗口 \(id) | level=\(currentLevel.rawValue) "
             + "| 当前共 \(panels.count) 个")
        return panel
    }

    func openEdgePage(_ id: String, identity: NoteAppearanceIdentity, frame: NSRect) -> NotePanel? {
        guard !notesInOperation.contains(id), NoteStore.shared.resolveAppearanceIdentity(identity) == id,
              panels[id] == nil || panels[id]?.noteAppearanceIdentity == identity else { return nil }
        return open(id, focus: false, createIfMissing: false, edgeFrame: frame)
    }

    func recordFreeWindow(_ panel: NotePanel, near pointer: CGPoint) {
        guard panels[panel.noteID] === panel else { return }
        var target = panel.frame
        target.origin = CGPoint(x: pointer.x - target.width / 2, y: pointer.y - target.height + 24)
        panel.setFrame(Self.safeFrame(target, pointer: pointer), display: true)
        NoteStore.shared.saveFrame(panel.frameForPersistence, for: panel.noteID)
        rememberSession()
    }

    func newNote() {
        // 建文件这件事已经收进 open() 里统一做了 ——
        // 之前只有这条路径建文件，启动自带的窗口不建，才出了「那个窗口存不住」的问题。
        open(NoteStore.shared.newNoteID())
    }

    /// 程序化创建指定名称的空笔记，返回可打开的笔记 ID。
    func createNote(named name: String) throws -> String {
        let store = NoteStore.shared
        let id = try store.validatedRenameID(name)
        guard !isChangingNotesDirectory, !savingBeforeQuit else { throw NoteStore.FileChangeError.busy(id) }
        guard panels[id] == nil else { throw NoteStore.FileChangeError.exists(id) }
        return try store.createEmptyNote(named: id)
    }

    func promptNewNote(attachedTo parent: NSWindow? = nil) {
        presentNameDialog(title: L10n.text("新建笔记"), actionTitle: L10n.text("创建"),
                          initialName: NoteStore.shared.newNoteID(), attachedTo: parent,
                          submit: { name, respond in
                              respond(Result { try self.createNote(named: name) })
                          }, completion: { id in
                              self.open(id)
                          })
    }

    func promptRenameNote(_ id: String, attachedTo parent: NSWindow,
                          identity: NoteAppearanceIdentity? = nil,
                          completion: @escaping (String) -> Void = { _ in }) {
        presentNameDialog(title: L10n.text("重命名笔记"), actionTitle: L10n.text("重命名"),
                          initialName: id, attachedTo: parent,
                          submit: { name, respond in
                              if let identity, NoteStore.shared.resolveAppearanceIdentity(identity) != id {
                                  respond(.failure(NoteActionRouter.TargetUnavailable()))
                                  return
                              }
                              self.renameNote(id, to: name, identity: identity, completion: respond)
                          }, completion: completion)
    }

    private func presentNameDialog(title: String, actionTitle: String, initialName: String,
                                   attachedTo parent: NSWindow?, submit: @escaping NoteNameDialog.Submit,
                                   completion: @escaping (String) -> Void) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        if let nameDialog {
            nameDialog.makeKeyAndOrderFront(nil)
            return
        }
        guard !isChangingNotesDirectory, !savingBeforeQuit, parent?.attachedSheet == nil else { return }
        let directory = NoteStore.shared.root
        let dialog = NoteNameDialog(title: title, actionTitle: actionTitle, initialName: initialName) { name, respond in
            guard NoteStore.shared.root == directory else {
                respond(.failure(NoteStore.FileChangeError.directoryChanged))
                return
            }
            submit(name, respond)
        }
        nameDialog = dialog
        dialog.present(attachedTo: parent) { [weak self, weak dialog] in
            let acceptedID = dialog?.acceptedID
            self?.nameDialog = nil
            if let acceptedID { completion(acceptedID) }
        }
    }

    /// 启动时恢复上次会话
    func restoreSession() {
        let ids = NoteStore.shared.restorableNotes()
        guard !ids.isEmpty else {
            open("欢迎")
            return
        }
        onLog?("[session] 恢复上次打开的 \(ids.count) 个笔记")
        for id in ids { open(id, focus: false) }
        if Settings.shared.collapseOnLaunch {
            collapseAll(force: true)
        }
    }

    private func defaultFrame() -> NSRect {
        guard let screen = NSScreen.main else {
            return NSRect(x: 200, y: 200, width: 420, height: 340)
        }
        let v = screen.visibleFrame
        let step: CGFloat = 28
        let n = CGFloat(cascadeIndex % 8)
        cascadeIndex += 1
        let w: CGFloat = 420, h: CGFloat = 340
        let x = v.maxX - w - 24 - n * step
        let y = v.maxY - h - 24 - n * step
        return NSRect(x: max(v.minX + 12, x), y: max(v.minY + 12, y), width: w, height: h)
    }

    // MARK: - 关闭 / 删除

    /// 供已有探针和自检同步清理，真实关窗走 closeAfterSaving。
    func close(_ id: String) {
        guard let p = panels[id] else { return }
        NoteStore.shared.flush()
        removePanel(p)
        p.delegate = nil
        p.close()
        rememberSession()
        notifyChanged()
    }

    private func closeAll() {
        let open = Array(panels.values)
        for p in open {
            removePanel(p)
            p.delegate = nil
            p.close()
        }
        rememberSession()
        if !open.isEmpty { notifyChanged() }
    }

    func closeAfterSaving(_ id: String, completion: @escaping (Bool) -> Void = { _ in }) {
        guard let panel = panels[id] else { completion(true); return }
        cancelFrameInteraction(for: panel)
        guard beginNoteOperation(id) else { completion(false); return }
        saveBeforeClosing(panel) { [weak self] saved in
            guard let self else { completion(false); return }
            if saved, self.panels[id] === panel { panel.close() }
            self.finishNoteOperation(id)
            completion(saved)
        }
    }

    /// 退出时先保存每个编辑器，同时保留打开的笔记供下次恢复。
    func saveBeforeQuitting(completion: @escaping (Bool) -> Void) {
        guard !isChangingNotesDirectory else { completion(false); return }
        cancelFrameInteraction()
        savingBeforeQuit = true
        noteOperations.notify(queue: .main) {
            self.saveAllOpenNotes { saved in
                if saved {
                    let openIDs = self.restorablePanelIDs
                    NoteStore.shared.rememberOpenNotes(openIDs)
                    self.onLog?("[session] 已保存退出前的 \(openIDs.count) 个笔记")
                } else {
                    self.savingBeforeQuit = false
                }
                completion(saved)
            }
        }
    }

    /// 锁住会写入或打开笔记的入口，完成已开始的操作，然后冻结所有编辑器取快照。
    /// 只有每篇笔记都已落盘并且新目录可用，才会关闭旧窗口并提交切换。
    func changeNotesDirectory(prepare: @escaping () throws -> Void, activate: @escaping () -> Void,
                              completion: @escaping (Result<Void, Error>) -> Void) {
        guard !isChangingNotesDirectory, !savingBeforeQuit else {
            completion(.failure(NoteStore.DirectoryChangeError.busy))
            return
        }
        MainActor.assumeIsolated { TeleprompterCoordinator.shared.libraryWillChange() }
        cancelFrameInteraction()
        isChangingNotesDirectory = true
        EdgeTabs.shared.libraryWillChange()
        MainActor.assumeIsolated { DraftInboxWindow.shared.hideForLibraryChange() }
        NoteAppearancePopover.shared.close()
        noteOperations.notify(queue: .main) {
            self.saveAllOpenNotes { saved in
                let store = NoteStore.shared
                store.flush()
                let result = Result {
                    guard saved, store.pendingWriteCount == 0 else {
                        throw NoteStore.DirectoryChangeError.unsaved
                    }
                    try prepare()
                    self.closeAll()
                    activate()
                }
                if case .failure = result {
                    for panel in self.panels.values { panel.editorView?.resumeEditing() }
                }
                self.isChangingNotesDirectory = false
                EdgeTabs.shared.libraryDidChange()
                if case .success = result { MainActor.assumeIsolated { LibraryOperations.shared.activate() } }
                completion(result)
            }
        }
    }

    private func saveAllOpenNotes(completion: @escaping (Bool) -> Void) {
        let group = DispatchGroup()
        var allSaved = true
        for panel in panels.values {
            group.enter()
            saveBeforeClosing(panel) { saved in
                allSaved = allSaved && saved
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !allSaved {
                for panel in self.panels.values {
                    panel.editorView?.resumeEditing()
                }
            }
            completion(allSaved)
        }
    }

    private func saveBeforeClosing(_ panel: NotePanel, showError: Bool = true,
                                   identity: NoteAppearanceIdentity? = nil,
                                   completion: @escaping (Bool) -> Void) {
        let id = panel.noteID
        let store = NoteStore.shared
        guard let editor = panel.editorView else {
            completion(store.flushPendingWrite(for: id))
            return
        }
        editor.snapshotForClose { [weak self, weak panel, weak editor] ready, markdown in
            guard let panel, self?.panels[id] === panel else { completion(true); return }
            if let identity, store.resolveAppearanceIdentity(identity) != id {
                editor?.resumeEditing()
                completion(false)
                return
            }
            guard ready else {
                editor?.resumeEditing()
                if showError { CaptureToast.shared.show(L10n.text("「\(id)」保存未完成，请重试"), accent: .systemRed) }
                completion(false)
                return
            }
            if let markdown, store.hasPendingWrite(id) || NoteStore.toDiskForm(markdown) != store.load(id) {
                store.scheduleSave(id, markdown: markdown)
            }
            let saved = store.flushPendingWrite(for: id)
            if !saved { editor?.resumeEditing() }
            completion(saved)
        }
    }

    func renameNote(_ id: String, to name: String, identity: NoteAppearanceIdentity? = nil,
                    completion: @escaping (Result<String, Error>) -> Void) {
        let store = NoteStore.shared
        let newID: String
        do {
            newID = try store.validatedRenameID(name)
        } catch {
            completion(.failure(error))
            return
        }
        guard newID != id else { completion(.success(id)); return }
        if let panel = panels[id] { cancelFrameInteraction(for: panel) }

        performFileChange(for: id, identity: identity, completion: completion) { panel in
            defer { panel?.editorView?.resumeEditing() }
            guard self.panels[newID] == nil else { throw NoteStore.FileChangeError.exists(newID) }
            let renamedID = try store.rename(id, to: newID)
            if let panel {
                self.panels.removeValue(forKey: id)
                self.panels[renamedID] = panel
                if let index = self.recentNoteIDs.firstIndex(of: id) { self.recentNoteIDs[index] = renamedID }
                panel.updateNoteID(renamedID)
                self.rememberSession()
            }
            self.notifyChanged()
            self.onLog?("[notes] 已重命名 \(id) → \(renamedID)")
            return renamedID
        }
    }

    func moveNoteToTrash(_ id: String, identity: NoteAppearanceIdentity? = nil,
                         undoBatch: UUID? = nil,
                         completion: @escaping (Result<Void, Error>) -> Void) {
        if let panel = panels[id] { cancelFrameInteraction(for: panel) }
        performFileChange(for: id, identity: identity, completion: completion) { panel in
            do {
                try NoteStore.shared.moveToTrash(id, undoBatch: undoBatch)
            } catch {
                panel?.editorView?.resumeEditing()
                throw error
            }
            if let panel {
                self.removePanel(panel)
                panel.delegate = nil
                panel.close()
                self.rememberSession()
            }
            self.notifyChanged()
            self.onLog?("[notes] 已移到废纸篓 \(id)")
        }
    }

    /// OCR 和附图共用这一条追加链路。先取未落盘的编辑器内容，再写文件并同步打开的编辑器。
    func appendCapture(to id: String, markdown: String, completion: @escaping (Bool) -> Void) {
        performFileChange(for: id, completion: { completion((try? $0.get()) ?? false) }) { panel in
            let store = NoteStore.shared
            let editor = panel?.editorView
            defer { editor?.resumeEditing() }
            guard store.appendText(markdown, to: id) else { return false }
            editor?.load(markdown: NoteStore.toEditorForm(store.loadForEditor(id)))
            return true
        }
    }

    /// 划词仍通过打开的编辑器追加，目录切换等待本次编辑和落盘完成。
    func appendDailyCapture(to id: String, markdown: String, completion: @escaping (Bool) -> Void) {
        guard beginNoteOperation(id) else { completion(false); return }
        let finish: (Bool) -> Void = { saved in
            self.finishNoteOperation(id)
            completion(saved)
        }
        guard let panel = panels[id], let editor = panel.editorView else {
            finish(NoteStore.shared.appendText(markdown, to: id))
            return
        }
        editor.appendMarkdown(markdown) { appended in
            guard appended else { finish(false); return }
            self.saveBeforeClosing(panel) { saved in
                editor.resumeEditing()
                finish(saved)
            }
        }
    }

    private func performFileChange<Value>(for id: String,
                                          identity: NoteAppearanceIdentity? = nil,
                                          completion: @escaping (Result<Value, Error>) -> Void,
                                          change: @escaping (NotePanel?) throws -> Value) {
        if let identity, NoteStore.shared.resolveAppearanceIdentity(identity) != id {
            completion(.failure(NoteActionRouter.TargetUnavailable()))
            return
        }
        guard beginNoteOperation(id) else {
            completion(.failure(NoteStore.FileChangeError.busy(id)))
            return
        }
        let panel = panels[id]
        let finish: (Bool) -> Void = { saved in
            let result = Result {
                if let identity, NoteStore.shared.resolveAppearanceIdentity(identity) != id {
                    panel?.editorView?.resumeEditing()
                    throw NoteActionRouter.TargetUnavailable()
                }
                guard saved else { throw NoteStore.FileChangeError.unsaved(id) }
                return try change(panel)
            }
            self.finishNoteOperation(id)
            completion(result)
        }
        if let panel {
            saveBeforeClosing(panel, showError: false, identity: identity, completion: finish)
        } else {
            finish(true)
        }
    }

    private func beginNoteOperation(_ id: String) -> Bool {
        guard !savingBeforeQuit, !isChangingNotesDirectory, notesInOperation.insert(id).inserted else { return false }
        noteOperations.enter()
        return true
    }

    /// 归档前保存并锁定这批编辑器，避免旧的网页编辑器快照覆盖刚归档的内容。
    func withSavedNotesForTriage<Value>(_ ids: Set<String>,
                                       requireCleanEditors: Bool = false,
                                       change: @escaping () -> (Value, Set<String>),
                                       completion: @escaping (Result<Value, Error>) -> Void) {
        var locked: [String] = []
        for id in ids.sorted() {
            guard beginNoteOperation(id) else {
                for acquired in locked { finishNoteOperation(acquired) }
                completion(.failure(NoteStore.FileChangeError.busy(id)))
                return
            }
            locked.append(id)
        }

        let group = DispatchGroup()
        var saved = true
        var preparationError: Error?
        let notes = NoteStore.shared
        for id in locked {
            if requireCleanEditors {
                if notes.pendingMarkdown(for: id) != nil {
                    preparationError = LibraryOperations.Failure.editorHasUnpostedChanges(id)
                    continue
                }
                guard let panel = panels[id] else { continue }
                guard let editor = panel.editorView, editor.hasLoadedDocumentForPresentation,
                      notes.editorMatchesDisk(id) else {
                    preparationError = LibraryOperations.Failure.versionChanged(id)
                    continue
                }
                // A passive drop must not silently publish or discard dirty editor text.
                // Freeze and inspect the existing save bridge without scheduling any save.
                group.enter()
                editor.snapshotForClose(suspendChangeBridge: false) { ready, unposted in
                    if !ready || unposted != nil || notes.pendingMarkdown(for: id) != nil {
                        preparationError = LibraryOperations.Failure.editorHasUnpostedChanges(id)
                    } else if !notes.editorMatchesDisk(id) {
                        preparationError = LibraryOperations.Failure.versionChanged(id)
                    }
                    group.leave()
                }
            } else if let panel = panels[id] {
                group.enter()
                saveBeforeClosing(panel, showError: false) { ready in
                    saved = saved && ready
                    group.leave()
                }
            } else {
                let ready = notes.flushPendingWrite(for: id)
                saved = saved && ready
            }
        }
        group.notify(queue: .main) {
            let result: Result<Value, Error>
            if let preparationError {
                result = .failure(preparationError)
            } else if requireCleanEditors, let id = locked.first(where: { notes.pendingMarkdown(for: $0) != nil }) {
                // The editor is already read-only, but a previously queued edit
                // might have crossed the bridge while the snapshot finished.
                result = .failure(LibraryOperations.Failure.editorHasUnpostedChanges(id))
            } else if saved {
                let (value, changed) = change()
                for id in changed {
                    if let panel = self.panels[id], (try? notes.aiSnapshot(id))?.data == nil,
                       !FileManager.default.fileExists(atPath: notes.url(for: id).path) {
                        self.removePanel(panel)
                        panel.delegate = nil
                        panel.close()
                    } else {
                        self.panels[id]?.editorView?.load(markdown: NoteStore.toEditorForm(notes.loadForEditor(id)))
                    }
                }
                if !changed.isEmpty { self.rememberSession(); self.notifyChanged() }
                result = .success(value)
            } else {
                result = .failure(NoteStore.DirectoryChangeError.unsaved)
            }
            for id in locked {
                self.panels[id]?.editorView?.resumeEditing()
                self.finishNoteOperation(id)
            }
            completion(result)
        }
    }

    private func finishNoteOperation(_ id: String) {
        notesInOperation.remove(id)
        noteOperations.leave()
    }

    /// 删除笔记（文件一起删）
    func deleteNote(_ id: String) {
        close(id)
        NoteStore.shared.delete(id)
        onLog?("[window] 已删除笔记 \(id)")
    }

    private func removePanel(_ panel: NotePanel) {
        EdgeTabs.shared.panelClosed(panel)
        let id = panel.noteID
        if interactionPanel === panel { discardFrameInteraction(restoring: false) }
        if let identity = panel.noteAppearanceIdentity, appearancePreview?.identity == identity {
            appearancePreview = nil
        }
        panel.editorView?.detachFromNote()
        panel.onAIRequest = nil
        panel.onRenameRequest = nil
        recentNoteIDs.removeAll { $0 == id }
        panels.removeValue(forKey: id)
    }

    // MARK: - 显隐 / 收起

    private func restoreVisibility() {
        guard hiddenAll else { return }
        hiddenAll = false
        for p in panels.values where !p.isInEdgePage { p.orderFrontRegardless() }
        notifyChanged()
    }

    func toggleAll() {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        cancelFrameInteraction()
        hiddenAll.toggle()
        if hiddenAll { EdgeTabs.shared.dismissSidePage() }
        for p in panels.values where !p.isInEdgePage {
            if hiddenAll { p.orderOut(nil) } else { p.orderFrontRegardless() }
        }
        notifyChanged()
        onLog?("[window] \(hiddenAll ? "隐藏" : "显示")全部笔记（共 \(panels.count) 个）")
    }

    /// 全部收起 / 展开。传 force 可指定目标状态而非切换。
    func collapseAll(force: Bool? = nil) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        let target = force ?? !isCollapsed
        if target { EdgeTabs.shared.dismissSidePage() }
        let free = panels.values.filter { !$0.isInEdgePage }
        guard free.contains(where: { $0.isCollapsed != target }) else { return }
        for panel in free { panel.setCollapsed(target) }
        onLog?("[window] 全部\(target ? "收起" : "展开")（\(panels.count) 个窗口）")
    }

    var isCollapsed: Bool {
        let free = panels.values.filter { !$0.isInEdgePage }
        return !free.isEmpty && free.allSatisfy(\.isCollapsed)
    }

    // MARK: - 设置

    private static let selectionAIPrompts: [(id: String, prompt: AIPopupPanel.Prompt)] = [
        ("summarize", .init(title: L10n.text("提炼要点"), text: "提炼要点。仅概括选中文字的核心内容与结论。")),
        ("rewrite", .init(title: L10n.text("润色改写"), text: "润色改写选中文字，保持原意与语种，仅输出改写后的内容。")),
        ("translate", .init(title: L10n.text("中英互译"), text: "中英互译。中文译成英文，英文译成简体中文，只输出译文。")),
        ("explain", .init(title: L10n.text("解释概念"), text: "解释选中文字中的概念。用通俗表达说明含义，可举简短例子。")),
        ("checklist", .init(title: L10n.text("转为待办清单"), text: "转为待办清单，每项以标准 Markdown 的 - [ ] 开头。只输出清单，不加代码围栏，不编造任务。")),
    ]

    private func canUseEditorAI(_ panel: NotePanel?, noteID: String, directory: URL) -> Bool {
        guard let panel else { return false }
        return Settings.shared.aiEnabled && !isChangingNotesDirectory && !savingBeforeQuit
            && !notesInOperation.contains(noteID) && panel.noteID == noteID
            && panels[noteID] === panel && NoteStore.shared.root == directory
    }

    private func askAIAboutSelection(_ selection: WebEditorView.AISelection, in panel: NotePanel) {
        let id = panel.noteID
        let directory = NoteStore.shared.root
        guard canUseEditorAI(panel, noteID: id, directory: directory) else { return }
        let prompts = Self.selectionAIPrompts
        let instruction = prompts.first { $0.id == selection.preset }?.prompt.text
        guard instruction != nil || selection.preset == "custom" else { return }
        editorAIRequest = UUID()
        AIPopupPanel.show(title: L10n.text("选字 AI"), context: "笔记「\(id)」中的选中文字：\n\(selection.text)",
                          preview: selection.text, anchor: selection.anchor ?? panel.frame,
                          prompts: prompts.map(\.prompt),
                          actions: [
                            aiEditAction("替换选中", .replace, panel: panel, noteID: id, directory: directory,
                                         displayTitle: L10n.text("替换选中"), selection: selection.token),
                            aiEditAction("插到下方", .below, panel: panel, noteID: id, directory: directory,
                                         displayTitle: L10n.text("插到下方"), selection: selection.token),
                          ], initialPrompt: instruction)
    }

    private func askAIAboutNote(_ command: NotePanel.AICommand, in panel: NotePanel, anchor: NSRect) {
        let id = panel.noteID
        let directory = NoteStore.shared.root
        guard canUseEditorAI(panel, noteID: id, directory: directory), let editor = panel.editorView else { return }
        let request = UUID()
        editorAIRequest = request
        editor.readForAI { [weak self, weak panel] markdown in
            guard let self, let panel, self.editorAIRequest == request,
                  self.canUseEditorAI(panel, noteID: id, directory: directory) else { return }
            guard let markdown, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                CaptureToast.shared.show(markdown == nil ? L10n.text("暂时无法读取笔记，请稍后重试") : L10n.text("这篇笔记还没有正文"),
                                         accent: .systemOrange)
                return
            }
            let prompts = NotePanel.AICommand.allCases.compactMap { choice in
                choice.prompt.map { AIPopupPanel.Prompt(title: choice.title, text: $0) }
            }
            AIPopupPanel.show(title: L10n.text("全文 AI 助手"), context: "笔记「\(id)」当前全文：\n\(NoteStore.toDiskForm(markdown))",
                              anchor: anchor, prompts: prompts, actions: [
                                self.aiEditAction("插入文首", .start, panel: panel, noteID: id, directory: directory,
                                                  displayTitle: L10n.text("插入文首")),
                                self.aiEditAction("追加文末", .end, panel: panel, noteID: id, directory: directory,
                                                  displayTitle: L10n.text("追加文末")),
                              ], initialPrompt: command.prompt)
        }
    }

    @MainActor
    func replaceSelectionWithMultimodal(_ markdown: String, title: String, displayTitle: String,
                                        assets: [ReversibleOperation.Change], target: NoteAppearanceIdentity,
                                        permitted: @escaping @MainActor () -> Bool, completion: @escaping (Bool) -> Void) {
        guard permitted(), let id = NoteStore.shared.resolveAppearanceIdentity(target), let panel = panels[id],
              panel.noteAppearanceIdentity == target, let editor = panel.editorView else {
            CaptureToast.shared.show(L10n.text("请在当前笔记中选中文字后再替换"), accent: .systemOrange)
            completion(false)
            return
        }
        let directory = NoteStore.shared.root
        editor.recordMultimodalSelection { [weak self, weak panel] token in
            MainActor.assumeIsolated {
                guard let self, let panel, permitted(), let token,
                      NoteStore.shared.resolveAppearanceIdentity(target) == id else {
                    CaptureToast.shared.show(L10n.text("当前选区已失效，请返回笔记重新选择"), accent: .systemOrange)
                    completion(false)
                    return
                }
                let action = self.aiEditAction(title, .replace, panel: panel, noteID: id, directory: directory,
                    displayTitle: displayTitle, selection: token, requirements: .init(assets: assets, permitted: permitted, completed: completion))
                action.perform(markdown)
            }
        }
    }

    private struct MultimodalReplacement {
        let assets: [ReversibleOperation.Change]
        let permitted: @MainActor () -> Bool
        let completed: (Bool) -> Void
    }

    private func aiEditAction(_ title: String, _ placement: WebEditorView.AIPlacement, panel: NotePanel,
                              noteID: String, directory: URL, displayTitle: String? = nil, selection: String? = nil,
                              requirements: MultimodalReplacement? = nil) -> AIPopupPanel.Action {
        let manager = self
        let expectedLibrary = NoteStore.shared.appearanceLibraryID()
        let actionName = displayTitle ?? title
        return AIPopupPanel.Action(title: actionName) { [weak manager, weak panel] markdown in
            guard requirements?.permitted() != false, let manager, let panel, let library = expectedLibrary,
                  manager.canUseEditorAI(panel, noteID: noteID, directory: directory),
                  let editor = panel.editorView, manager.beginNoteOperation(noteID) else {
                CaptureToast.shared.show(L10n.text("笔记窗口已变更或正在保存，请重试"), accent: .systemOrange)
                requirements?.completed(false)
                return
            }
            let operationID = UUID()
            editor.prepareAIResult(markdown, placement: placement, selection: selection, operationID: operationID,
                                   requireLiveSelection: requirements != nil) { status, plan in
                func end(commit: Bool) {
                    editor.finishAIResult(operationID, commit: commit) { applied in
                        if commit, !applied, manager.panels[noteID] === panel {
                            editor.load(markdown: NoteStore.toEditorForm(NoteStore.shared.loadForEditor(noteID)))
                        }
                        manager.finishNoteOperation(noteID)
                        requirements?.completed(commit)
                    }
                }
                guard MainActor.assumeIsolated({ requirements?.permitted() != false }) else {
                    end(commit: false)
                    return
                }
                guard let plan else {
                    switch status {
                    case .stale: CaptureToast.shared.show(L10n.text("原选区所在的笔记已修改，请重新选中文字"), accent: .systemOrange)
                    case .empty: CaptureToast.shared.show(L10n.text("回答没有可插入的内容"), accent: .systemOrange)
                    default: CaptureToast.shared.show(L10n.text("暂时无法应用回答，请重试"), accent: .systemOrange)
                    }
                    end(commit: false)
                    return
                }
                let notes = NoteStore.shared
                do {
                    guard notes.appearanceLibraryID() == library, !manager.isChangingNotesDirectory,
                          manager.panels[noteID] === panel else { throw LibraryOperations.Failure.libraryChanged }
                    if plan.hasUnpostedChanges || notes.hasPendingWrite(noteID) {
                        notes.scheduleSave(noteID, markdown: plan.before)
                        guard notes.flushPendingWrite(for: noteID) else { throw NoteStore.FileChangeError.unsaved(noteID) }
                    } else if !notes.editorMatchesDisk(noteID) {
                        throw LibraryOperations.Failure.versionChanged(noteID)
                    }
                    let snapshot = try notes.aiSnapshot(noteID)
                    let before = try LibraryOperations.markdown(snapshot)
                    guard snapshot.data != nil,
                          let patch = NoteAITextPatch.apply(before: NoteStore.toDiskForm(plan.before),
                            after: NoteStore.toDiskForm(plan.after), to: before) else {
                        throw LibraryOperations.Failure.versionChanged(noteID)
                    }
                    let label = "\(title) · \(noteID)"
                    guard LibraryOperations.confirmWrite(title: "\(actionName) · \(noteID)", before: patch.removed, after: patch.inserted) else {
                        end(commit: false)
                        return
                    }
                    guard MainActor.assumeIsolated({ requirements?.permitted() != false }),
                          Settings.shared.aiEnabled, notes.appearanceLibraryID() == library,
                          !manager.isChangingNotesDirectory, manager.panels[noteID] === panel else {
                        throw LibraryOperations.Failure.libraryChanged
                    }
                    let references = DraftAttachmentReferences.inMarkdown(before)
                        .union(DraftAttachmentReferences.inMarkdown(patch.result))
                    let operation = ReversibleOperation(operationID: operationID, libraryID: library,
                        kind: placement == .replace ? .replaceAI : .insertAI, title: label,
                        changes: (requirements?.assets ?? []) + [.init(target: .note(noteID), before: snapshot.data, after: Data(patch.result.utf8),
                                        blockChanges: [.init(blockID: plan.blockID, afterOffset: patch.offsetAfter,
                                                            before: patch.removed, after: patch.inserted)],
                                        expectedVersion: snapshot.version)], attachmentReferences: references)
                    let record = try LibraryOperations.shared.commit(operation)
                    end(commit: true)
                    LibraryOperations.shared.showCommitted(record)
                    if requirements == nil { AIPopupPanel.markCurrentOutputSaved(markdown) }
                } catch {
                    end(commit: false)
                    CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange)
                }
            }
        }
    }

    /// 层级与字号（设置变化时调用）
    func applySettings() {
        let lvl = currentLevel
        let fs = Settings.shared.noteFontSize
        let family = Settings.shared.noteFontFamily
        let sharingType = Settings.shared.windowSharingType
        for panel in panels.values {
            panel.sharingType = sharingType
            panel.updateAIControls()
            panel.editorView?.setAIEnabled(Settings.shared.aiEnabled)
            if panel.isPinnedOnTop { panel.applyFloating(level: lvl) }
            panel.editorView?.setTextStyles(Settings.shared.textStyles(for: panel.noteID))
        }
        onLog?("[settings] 已应用：层级=\(lvl.rawValue) 字号=\(Int(fs))pt "
               + "字体=\(FontCatalog.label(for: family))")
    }

    func refreshNoteAppearances(for identity: NoteAppearanceIdentity? = nil) {
        for panel in panels.values where identity == nil || panel.noteAppearanceIdentity == identity {
            applyNoteAppearance(to: panel)
        }
    }

    func previewNoteAppearance(for identity: NoteAppearanceIdentity,
                               overrides: NoteAppearanceOverrides? = nil,
                               defaults: NoteAppearance.Defaults? = nil) {
        if overrides == nil && defaults == nil {
            if appearancePreview?.identity == identity { appearancePreview = nil }
        } else {
            appearancePreview = (identity, overrides, defaults)
        }
        refreshNoteAppearances(for: identity)
    }

    private func applyNoteAppearance(to panel: NotePanel) {
        let preview = appearancePreview.flatMap { $0.identity == panel.noteAppearanceIdentity ? $0 : nil }
        let overrides = preview?.overrides
            ?? panel.noteAppearanceIdentity.flatMap { NoteStore.shared.appearanceOverrides(for: $0) } ?? .init()
        let resolved = NoteAppearance.resolve(overrides: overrides,
            defaults: preview?.defaults ?? Settings.shared.noteAppearanceDefaults,
            systemDark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            reducedTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        panel.renderNoteAppearance(resolved)
    }

    /// ⌥⌘L：在「普通置顶」和「盖住菜单栏」之间切换
    func toggleMenuBarCover() -> PanelLevel {
        Settings.shared.coverMenuBar.toggle()
        return currentLevel
    }

    // MARK: - 外部改动同步

    /// 磁盘上的笔记被外部改了（Obsidian / VS Code），把打开的窗口刷新过来。
    /// 只有当磁盘内容与本 App 最后一次写入的内容不同时才刷新，
    /// 避免把自己刚写的又读回来打断正在输入的用户。
    func reloadFromDisk(_ ids: Set<String>, force: Bool = false) {
        guard !isChangingNotesDirectory else { return }
        let store = NoteStore.shared
        let scope = store.root
        for id in ids {
            guard let panel = panels[id], let editor = panel.editorView else { continue }
            if !force, store.editorMatchesDisk(id) { continue }
            if store.hasPendingWrite(id) {
                _ = store.flushPendingWrite(for: id)
                continue
            }
            guard beginNoteOperation(id) else { continue }
            editor.snapshotForClose { [weak self, weak panel, weak editor] ready, unposted in
                guard let self else { return }
                defer { self.finishNoteOperation(id); editor?.resumeEditing() }
                guard let panel, let editor, self.panels[id] === panel, store.root == scope, ready else { return }
                if let unposted {
                    store.scheduleSave(id, markdown: unposted)
                    _ = store.flushPendingWrite(for: id)
                    return
                }
                if store.hasPendingWrite(id) { _ = store.flushPendingWrite(for: id); return }
                let identity = store.appearanceIdentity(for: id)
                if panel.noteAppearanceIdentity != identity {
                    panel.noteAppearanceIdentity = identity
                    self.applyNoteAppearance(to: panel)
                }
                editor.load(markdown: NoteStore.toEditorForm(store.loadForEditor(id)))
                self.onLog?("[sync] 已读取外部版本：\(id)")
            }
        }
    }

    // MARK: - 导出

    /// 取某个笔记的 HTML（用于导出 RTF / 复制富文本）
    func requestHTML(for id: String, completion: @escaping (String?) -> Void) {
        guard let editor = editor(for: id) else { completion(nil); return }
        editor.evaluate("window.FloatNotes._startHTMLExport();") { _ in
            self.pollHTML(editor: editor, attempt: 0, completion: completion)
        }
    }

    private func pollHTML(editor: WebEditorView, attempt: Int,
                          completion: @escaping (String?) -> Void) {
        if attempt > 25 { completion(nil); return }
        editor.evaluate("window.__fnHtml ? JSON.stringify(window.__fnHtml) : 'null'") { raw in
            guard let s = raw as? String, s != "null",
                  let d = s.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  (o["done"] as? Bool) == true else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    self.pollHTML(editor: editor, attempt: attempt + 1, completion: completion)
                }
                return
            }
            completion(o["value"] as? String)
        }
    }

    // MARK: - 会话

    private func rememberSession() {
        // AppKit 会在退出阶段逐个关闭窗口。保留已经记录的退出前会话。
        guard !savingBeforeQuit else { return }
        NoteStore.shared.rememberOpenNotes(restorablePanelIDs)
    }

    private var restorablePanelIDs: [String] {
        panels.values.filter { !$0.isInEdgePage }.map(\.noteID).sorted()
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: - 诊断 / 自检

    func editor(for id: String) -> WebEditorView? {
        panels[id]?.editorView
    }

    func panel(for id: String) -> NotePanel? { panels[id] }

    func diagnostics() -> String {
        guard !panels.isEmpty else { return "（没有打开的笔记窗口）" }
        return panels.map { id, p in
            let cb = p.collectionBehavior
            var flags: [String] = []
            if cb.contains(.canJoinAllSpaces) { flags.append("canJoinAllSpaces") }
            if cb.contains(.fullScreenAuxiliary) { flags.append("fullScreenAuxiliary") }
            if cb.contains(.stationary) { flags.append("stationary") }
            return """
              · \(id)
                  level=\(p.level.rawValue)  pinned=\(p.isPinnedOnTop)  collapsed=\(p.isCollapsed)  \
                isFloatingPanel=\(p.isFloatingPanel)  \
                hidesOnDeactivate=\(p.hidesOnDeactivate)  visible=\(p.isVisible)
                  behavior=[\(flags.joined(separator: ", "))]
                  frame=\(NSStringFromRect(p.frame))
                  savedFrame=\(NSStringFromRect(p.frameForPersistence))
                  editorFrame=\(p.editorView.map { NSStringFromRect($0.frame) } ?? "none")
            """
        }.joined(separator: "\n")
    }

    // MARK: - Window geometry interaction

    var isTrackingWindowGeometry: Bool { frameInteraction?.isTracking == true }

    func isTrackingWindowGeometry(for panel: NotePanel) -> Bool {
        interactionPanel === panel && isTrackingWindowGeometry
    }

    func beginFrameMove(_ panel: NotePanel, source: WindowFrameInteraction.MoveSource, at pointer: NSPoint) {
        beginFrameInteraction(panel, kind: .move(source), at: pointer)
    }

    private func beginFrameInteraction(_ panel: NotePanel, kind: WindowFrameInteraction.Kind, at pointer: NSPoint) {
        guard frameInteraction == nil, panels[panel.noteID] === panel, panel.isVisible,
              !savingBeforeQuit, !isChangingNotesDirectory, !notesInOperation.contains(panel.noteID) else { return }
        interactionPanel = panel
        let interaction = WindowFrameInteraction(kind: kind, frame: panel.frame, pointer: pointer,
                                                 startDisplay: panel.screen.flatMap(Self.displayNumber))
        frameInteraction = interaction
        if interaction.isTracking {
            beginTrackingFrame(interaction.id)
            if EdgeTabs.shared.isStarted { EdgeTabs.shared.setNativeResize(true) }
        }
    }

    @discardableResult
    func updateFrameMove(to pointer: NSPoint) -> Bool {
        guard let panel = interactionPanel, var interaction = frameInteraction else { return false }
        let wasTracking = interaction.isTracking
        guard let origin = interaction.moveOrigin(to: pointer) else { return false }
        frameInteraction = interaction
        if !wasTracking { beginTrackingFrame(interaction.id) }
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if EdgeTabs.shared.isStarted { EdgeTabs.shared.trackWindowMove(panel, gesture: interaction.id, pointer: pointer) }
        return true
    }

    func finishFrameMove(at pointer: NSPoint) {
        guard let panel = interactionPanel, let interaction = frameInteraction,
              case .move = interaction.kind else { return }
        guard interaction.isTracking else {
            clearFrameInteraction()
            return
        }
        updateFrameMove(to: pointer)
        guard frameInteraction?.id == interaction.id else { return }
        completeFrameInteraction(panel, pointer: pointer)
    }

    @discardableResult
    func cancelFrameInteraction(for target: NotePanel? = nil, onlyTracking: Bool = false) -> Bool {
        guard let interaction = frameInteraction, !onlyTracking || interaction.isTracking else { return false }
        if let target, target !== interactionPanel { return false }
        if interaction.kind == .liveResize, interactionPanel?.inLiveResize == true {
            // AppKit owns the nested resize loop. Hold the write gate until it actually ends.
            frameInteraction?.resizeInterrupted = true
        } else {
            discardFrameInteraction(restoring: true)
        }
        return true
    }

    func discardFrameInteractionForTermination() {
        discardFrameInteraction(restoring: false)
    }

    private func discardFrameInteraction(restoring: Bool) {
        guard let interaction = frameInteraction else { return }
        let panel = interactionPanel
        if EdgeTabs.shared.isStarted { EdgeTabs.shared.cancelWindowMove() }
        clearFrameInteraction()
        guard interaction.isTracking else { return }
        defer { endTrackingFrame() }
        if restoring, let panel, panel.isVisible {
            let recovered = Self.safeFrame(interaction.startFrame, startDisplay: interaction.startDisplay)
            if panel.frame != recovered { panel.setFrame(recovered, display: true) }
        }
    }

    private func clearFrameInteraction() {
        frameInteraction = nil
        interactionPanel = nil
    }

    private func beginTrackingFrame(_ id: UUID) {
        NoteStore.shared.beginFrameInteraction()
        if frameSignposter.isEnabled {
            frameSignpost = frameSignposter.beginInterval("Window geometry gesture", id: frameSignposter.makeSignpostID())
        }
        // A nested AppKit tracking loop can consume mouse-up before the local monitor sees it.
        // Give ordinary event delivery a grace tick, then roll back a gesture with no owner.
        frameReleaseObserved = false
        let check = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            guard let self, let interaction = self.frameInteraction, interaction.id == id else {
                timer.invalidate()
                return
            }
            if interaction.kind == .liveResize, self.interactionPanel?.inLiveResize == true { return }
            if NSEvent.pressedMouseButtons & 1 != 0 {
                self.frameReleaseObserved = false
                return
            }
            if self.frameReleaseObserved {
                self.discardFrameInteraction(restoring: true)
            } else {
                self.frameReleaseObserved = true
            }
        }
        frameReleaseWatch = check
        RunLoop.main.add(check, forMode: .common)
    }

    private func endTrackingFrame() {
        frameReleaseWatch?.invalidate()
        frameReleaseWatch = nil
        if let frameSignpost {
            frameSignposter.endInterval("Window geometry gesture", frameSignpost)
            self.frameSignpost = nil
        }
        NoteStore.shared.endFrameInteraction()
        if EdgeTabs.shared.isStarted { EdgeTabs.shared.setNativeResize(false) }
    }

    private func completeFrameInteraction(_ panel: NotePanel, pointer: NSPoint) {
        guard interactionPanel === panel, let interaction = frameInteraction, interaction.isTracking else { return }
        let edgeEnd: EdgeTabs.MoveEnd
        if interaction.kind != .liveResize, EdgeTabs.shared.isStarted {
            edgeEnd = EdgeTabs.shared.endWindowMove(panel, gesture: interaction.id,
                                                startFrame: interaction.startFrame, pointer: pointer)
        } else { edgeEnd = .ordinary }
        clearFrameInteraction()
        endTrackingFrame()
        switch edgeEnd {
        case .attach(let attachment):
            if EdgeTabs.shared.commitWindowAttachment(panel, to: attachment) { return }
        case .restoreSidePage:
            panel.setFrame(interaction.startFrame, display: true)
            return
        case .detachSidePage:
            EdgeTabs.shared.finishSidePageDetach(panel)
            rememberSession()
        case .ordinary:
            if panel.isInEdgePage { return }
        }
        let settled = Self.safeFrame(panel.frame, startDisplay: interaction.startDisplay,
                                     pointer: interaction.kind == .liveResize ? nil : pointer)
        if settled != panel.frame { panel.setFrame(settled, display: true) }
        if panel.frame != interaction.startFrame {
            NoteStore.shared.saveFrame(panel.frameForPersistence, for: panel.noteID)
        }
    }

    private func recoverFramesAfterScreenChange() {
        cancelFrameInteraction()
        for panel in panels.values where panel !== interactionPanel {
            let frame = Self.safeFrame(panel.frame)
            if frame != panel.frame { panel.setFrame(frame, display: true) }
        }
    }

    private static func displayNumber(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func safeFrame(_ frame: NSRect, startDisplay: UInt32? = nil, pointer: NSPoint? = nil) -> NSRect {
        let screens = NSScreen.screens
        let start = startDisplay.flatMap { number in screens.firstIndex { displayNumber($0) == number } }
        let index = WindowFrameInteraction.displayIndex(for: frame, displays: screens.map(\.frame),
                                                        startingAt: start, pointer: pointer)
        guard let screen = index.map({ screens[$0] }) ?? NSScreen.main ?? screens.first else { return frame }
        return WindowFrameInteraction.clamp(frame, to: screen.visibleFrame)
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let panel = sender as? NotePanel else { return true }
        closeAfterSaving(panel.noteID)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NotePanel else { return }
        NoteStore.shared.flush()
        removePanel(w)
        rememberSession()
        notifyChanged()
        onLog?("[window] 关闭 \(w.noteID)")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let w = notification.object as? NotePanel else { return }
        markActive(w.noteID)
    }

    func windowDidResignKey(_ notification: Notification) {
        if let panel = notification.object as? NotePanel { cancelFrameInteraction(for: panel) }
    }

    func windowWillMiniaturize(_ notification: Notification) {
        if let panel = notification.object as? NotePanel { cancelFrameInteraction(for: panel) }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard let panel = notification.object as? NotePanel else { return }
        if frameInteraction?.kind == .liveResize { return }
        cancelFrameInteraction()
        beginFrameInteraction(panel, kind: .liveResize, at: NSEvent.mouseLocation)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel = notification.object as? NotePanel, interactionPanel === panel,
              let interaction = frameInteraction, interaction.kind == .liveResize else { return }
        if interaction.resizeInterrupted || NSEvent.pressedMouseButtons & 1 != 0 {
            discardFrameInteraction(restoring: true)
        } else {
            completeFrameInteraction(panel, pointer: NSEvent.mouseLocation)
        }
    }
}

private final class NoteNameDialog: MeetingSensitivePanel, NSTextFieldDelegate {
    typealias Submit = (String, @escaping (Result<String, Error>) -> Void) -> Void

    private static let width: CGFloat = 360
    private static let baseHeight: CGFloat = 126
    private static let inset: CGFloat = 20

    private let field: NSTextField
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton(title: L10n.text("取消"), target: nil, action: nil)
    private let confirmButton: NSButton
    private let submitName: Submit
    private var hasFocusedField = false
    private(set) var acceptedID: String?

    init(title: String, actionTitle: String, initialName: String, submit: @escaping Submit) {
        field = NSTextField(string: initialName)
        confirmButton = NSButton(title: actionTitle, target: nil, action: nil)
        submitName = submit
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.baseHeight),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        sharingType = Settings.shared.windowSharingType
        setAccessibilityIdentifier("FloatNotesNoteNameDialog")

        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: 15)
        field.placeholderString = L10n.text("笔记名称")
        field.setAccessibilityLabel(L10n.text("笔记名称"))
        field.setAccessibilityIdentifier("FloatNotesNoteName")
        field.delegate = self
        initialFirstResponder = field

        warning.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        warning.textColor = .systemRed
        warning.preferredMaxLayoutWidth = Self.width - 2 * Self.inset
        warning.isHidden = true

        cancelButton.target = self
        cancelButton.action = #selector(cancelDraft)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []
        confirmButton.target = self
        confirmButton.action = #selector(submitDraft)
        confirmButton.keyEquivalent = "\r"
        confirmButton.keyEquivalentModifierMask = []
        defaultButtonCell = confirmButton.cell as? NSButtonCell
        let buttons = NSStackView(views: [cancelButton, confirmButton])
        buttons.spacing = 8

        let content = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.baseHeight))
        contentView = content
        for child in [heading, field, warning, buttons] {
            child.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(child)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.inset),
            field.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            field.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: buttons.trailingAnchor),
            warning.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            warning.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            warning.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.inset),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
    }

    func present(attachedTo parent: NSWindow?, completion: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        if let parent {
            parent.beginSheet(self) { _ in completion() }
        } else {
            level = NSWindow.Level(rawValue: max(NSWindow.Level.modalPanel.rawValue,
                                                Settings.shared.panelLevel.level.rawValue))
            collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            center()
            NSApp.runModal(for: self)
            orderOut(nil)
            completion()
        }
    }

    override func becomeKey() {
        super.becomeKey()
        guard !hasFocusedField else { return }
        hasFocusedField = true
        field.selectText(nil)
    }

    // 输入框结束编辑也可能发送 target/action。只响应明确的键盘命令。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            submitDraft()
        case #selector(NSResponder.cancelOperation(_:)):
            cancelDraft()
        default:
            return false
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { cancelDraft() }

    @objc private func cancelDraft() {
        guard cancelButton.isEnabled else { return }
        dismiss()
    }

    @objc private func submitDraft() {
        guard confirmButton.isEnabled else { return }
        let draft = field.currentEditor()?.string ?? field.stringValue
        confirmButton.isEnabled = false
        cancelButton.isEnabled = false
        submitName(draft) { result in
            switch result {
            case .success(let id):
                self.acceptedID = id
                self.dismiss()
            case .failure(let error):
                self.confirmButton.isEnabled = true
                self.cancelButton.isEnabled = true
                self.warning.stringValue = error.localizedDescription
                self.warning.isHidden = false
                let height = self.warning.fittingSize.height
                self.setContentSize(NSSize(width: Self.width, height: Self.baseHeight + height + 8))
                self.field.selectText(nil)
            }
        }
    }

    private func dismiss() {
        if let parent = sheetParent {
            parent.endSheet(self)
        } else {
            NSApp.stopModal()
        }
    }
}

extension Notification.Name {
    static let floatNotesEditorReady = Notification.Name("floatNotesEditorReady")
}
