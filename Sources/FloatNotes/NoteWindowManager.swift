import AppKit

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
    func open(_ id: String, focus: Bool = true, prefill: String? = nil) -> NotePanel? {
        guard !isChangingNotesDirectory, !savingBeforeQuit else { return nil }
        if let existing = panels[id] {
            restoreVisibility()
            if existing.isCollapsed { existing.setCollapsed(false) }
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
        let store = NoteStore.shared
        store.touchNote(id)
        // 用户可能在 WebKit 就绪前就关窗。先把预填内容加入待写队列。
        if let prefill { store.scheduleSave(id, markdown: prefill) }

        let frame = store.loadFrame(for: id) ?? defaultFrame()
        let panel = NotePanel(noteID: id, frame: frame, level: currentLevel)
        panel.delegate = self

        let editor = WebEditorView(frame: .zero)
        editor.onLog = { [weak self] msg in self?.onLog?(msg) }
        editor.onReady = { [weak self, weak editor, weak panel] in
            guard let self, let editor, let panel, self.panels[panel.noteID] === panel else { return }
            // 磁盘上的相对附件路径由编辑器通过 floatnotes:// 加载。
            let currentID = panel.noteID
            let markdown = (currentID == id ? prefill : nil) ?? store.load(currentID)
            editor.load(markdown: NoteStore.toEditorForm(markdown))
            editor.setTextStyles(Settings.shared.textStyles(for: currentID))
            self.applyAppearance(to: panel, editor: editor)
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
            if let panel { self?.promptRenameNote(panel.noteID, attachedTo: panel) }
        }
        editor.setAIEnabled(Settings.shared.aiEnabled)
        panel.attachEditor(editor)
        applyAppearance(to: panel, editor: nil)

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
        presentNameDialog(title: "新建笔记", actionTitle: "创建",
                          initialName: NoteStore.shared.newNoteID(), attachedTo: parent,
                          submit: { name, respond in
                              respond(Result { try self.createNote(named: name) })
                          }, completion: { id in
                              self.open(id)
                          })
    }

    func promptRenameNote(_ id: String, attachedTo parent: NSWindow,
                          completion: @escaping (String) -> Void = { _ in }) {
        presentNameDialog(title: "重命名笔记", actionTitle: "重命名",
                          initialName: id, attachedTo: parent,
                          submit: { name, respond in
                              self.renameNote(id, to: name, completion: respond)
                          }, completion: completion)
    }

    private func presentNameDialog(title: String, actionTitle: String, initialName: String,
                                   attachedTo parent: NSWindow?, submit: @escaping NoteNameDialog.Submit,
                                   completion: @escaping (String) -> Void) {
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
        savingBeforeQuit = true
        noteOperations.notify(queue: .main) {
            self.saveAllOpenNotes { saved in
                if saved {
                    let openIDs = self.openIDs.sorted()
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
        isChangingNotesDirectory = true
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
                                   completion: @escaping (Bool) -> Void) {
        let id = panel.noteID
        let store = NoteStore.shared
        guard let editor = panel.editorView else {
            completion(store.flushPendingWrite(for: id))
            return
        }
        editor.snapshotForClose { [weak self, weak panel, weak editor] ready, markdown in
            guard let panel, self?.panels[id] === panel else { completion(true); return }
            guard ready else {
                editor?.resumeEditing()
                if showError { CaptureToast.shared.show("「\(id)」保存未完成，请重试", accent: .systemRed) }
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

    func renameNote(_ id: String, to name: String, completion: @escaping (Result<String, Error>) -> Void) {
        let store = NoteStore.shared
        let newID: String
        do {
            newID = try store.validatedRenameID(name)
        } catch {
            completion(.failure(error))
            return
        }
        guard newID != id else { completion(.success(id)); return }

        performFileChange(for: id, completion: completion) { panel in
            defer { panel?.editorView?.resumeEditing() }
            guard self.panels[newID] == nil else { throw NoteStore.FileChangeError.exists(newID) }
            let renamedID = try store.rename(id, to: newID)
            if let panel {
                self.panels.removeValue(forKey: id)
                self.panels[renamedID] = panel
                if let index = self.recentNoteIDs.firstIndex(of: id) { self.recentNoteIDs[index] = renamedID }
                panel.updateNoteID(renamedID)
                store.saveFrame(panel.frameForPersistence, for: renamedID)
                self.rememberSession()
            }
            self.notifyChanged()
            self.onLog?("[notes] 已重命名 \(id) → \(renamedID)")
            return renamedID
        }
    }

    func moveNoteToTrash(_ id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performFileChange(for: id, completion: completion) { panel in
            do {
                try NoteStore.shared.moveToTrash(id)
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
            editor?.load(markdown: NoteStore.toEditorForm(store.load(id)))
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
                                          completion: @escaping (Result<Value, Error>) -> Void,
                                          change: @escaping (NotePanel?) throws -> Value) {
        guard beginNoteOperation(id) else {
            completion(.failure(NoteStore.FileChangeError.busy(id)))
            return
        }
        let panel = panels[id]
        let finish: (Bool) -> Void = { saved in
            let result = Result {
                guard saved else { throw NoteStore.FileChangeError.unsaved(id) }
                return try change(panel)
            }
            self.finishNoteOperation(id)
            completion(result)
        }
        if let panel {
            saveBeforeClosing(panel, showError: false, completion: finish)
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
        for id in locked {
            if let panel = panels[id] {
                group.enter()
                saveBeforeClosing(panel, showError: false) { ready in
                    saved = saved && ready
                    group.leave()
                }
            } else {
                let ready = NoteStore.shared.flushPendingWrite(for: id)
                saved = saved && ready
            }
        }
        group.notify(queue: .main) {
            let result: Result<Value, Error>
            if saved {
                let (value, changed) = change()
                for id in changed {
                    self.panels[id]?.editorView?.load(markdown: NoteStore.toEditorForm(NoteStore.shared.load(id)))
                }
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
        let id = panel.noteID
        NoteStore.shared.saveFrame(panel.frameForPersistence, for: id)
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
        for (_, p) in panels { p.orderFrontRegardless() }
        notifyChanged()
    }

    func toggleAll() {
        hiddenAll.toggle()
        for (_, p) in panels {
            if hiddenAll { p.orderOut(nil) } else { p.orderFrontRegardless() }
        }
        notifyChanged()
        onLog?("[window] \(hiddenAll ? "隐藏" : "显示")全部笔记（共 \(panels.count) 个）")
    }

    /// 全部收起 / 展开。传 force 可指定目标状态而非切换。
    func collapseAll(force: Bool? = nil) {
        let target = force ?? !isCollapsed
        guard panels.values.contains(where: { $0.isCollapsed != target }) else { return }
        for panel in panels.values { panel.setCollapsed(target) }
        onLog?("[window] 全部\(target ? "收起" : "展开")（\(panels.count) 个窗口）")
    }

    var isCollapsed: Bool { !panels.isEmpty && panels.values.allSatisfy(\.isCollapsed) }

    // MARK: - 设置

    private static let selectionAIPrompts: [(id: String, prompt: AIPopupPanel.Prompt)] = [
        ("summarize", .init(title: "提炼要点", text: "提炼要点。仅概括选中文字的核心内容与结论。")),
        ("rewrite", .init(title: "润色改写", text: "润色改写选中文字，保持原意与语种，仅输出改写后的内容。")),
        ("translate", .init(title: "中英互译", text: "中英互译。中文译成英文，英文译成简体中文，只输出译文。")),
        ("explain", .init(title: "解释概念", text: "解释选中文字中的概念。用通俗表达说明含义，可举简短例子。")),
        ("checklist", .init(title: "转为待办清单", text: "转为待办清单，每项以标准 Markdown 的 - [ ] 开头。只输出清单，不加代码围栏，不编造任务。")),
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
        AIPopupPanel.show(title: "选字 AI", context: "笔记「\(id)」中的选中文字：\n\(selection.text)",
                          preview: selection.text, anchor: selection.anchor ?? panel.frame,
                          prompts: prompts.map(\.prompt),
                          actions: [
                            aiEditAction("替换选中", .replace, panel: panel, noteID: id,
                                         directory: directory, selection: selection.token),
                            aiEditAction("插到下方", .below, panel: panel, noteID: id,
                                         directory: directory, selection: selection.token),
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
                CaptureToast.shared.show(markdown == nil ? "暂时无法读取笔记，请稍后重试" : "这篇笔记还没有正文",
                                         accent: .systemOrange)
                return
            }
            let prompts = NotePanel.AICommand.allCases.compactMap { choice in
                choice.prompt.map { AIPopupPanel.Prompt(title: choice.title, text: $0) }
            }
            AIPopupPanel.show(title: "全文 AI 助手", context: "笔记「\(id)」当前全文：\n\(NoteStore.toDiskForm(markdown))",
                              anchor: anchor, prompts: prompts, actions: [
                                self.aiEditAction("插入文首", .start, panel: panel, noteID: id, directory: directory),
                                self.aiEditAction("追加文末", .end, panel: panel, noteID: id, directory: directory),
                              ], initialPrompt: command.prompt)
        }
    }

    private func aiEditAction(_ title: String, _ placement: WebEditorView.AIPlacement, panel: NotePanel,
                              noteID: String, directory: URL, selection: String? = nil) -> AIPopupPanel.Action {
        AIPopupPanel.Action(title: title) { [weak self, weak panel] markdown in
            guard let self, self.canUseEditorAI(panel, noteID: noteID, directory: directory),
                  let editor = panel?.editorView else {
                CaptureToast.shared.show("笔记窗口已变更或正在保存，请重试", accent: .systemOrange)
                return
            }
            editor.applyAIResult(markdown, placement: placement, selection: selection) { result in
                switch result {
                case .ok:
                    CaptureToast.shared.show("已应用到「\(noteID)」")
                case .stale:
                    CaptureToast.shared.show("原选区所在的笔记已修改，请重新选中文字", accent: .systemOrange)
                case .empty:
                    CaptureToast.shared.show("回答没有可插入的内容", accent: .systemOrange)
                case .disabled, .error:
                    CaptureToast.shared.show("暂时无法应用回答，请重试", accent: .systemOrange)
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
            applyAppearance(to: panel, editor: panel.editorView)
        }
        onLog?("[settings] 已应用：层级=\(lvl.rawValue) 字号=\(Int(fs))pt "
               + "字体=\(FontCatalog.label(for: family))")
    }

    private func applyAppearance(to panel: NotePanel, editor: WebEditorView?) {
        let id = panel.noteID
        let theme = Settings.shared.theme(for: id)
        let background = Settings.shared.background(for: id)
        let isDarkBackground = background == "none" ? nil : BackgroundCatalog.isDark(background)
        panel.updateHeaderAppearance(theme: theme, isDarkBackground: isDarkBackground)
        panel.applyAppearance(opacity: Settings.shared.opacity(for: id))
        let editorTheme = isDarkBackground.map { $0 ? "dark" : "light" } ?? theme
        editor?.setTheme(editorTheme)
        editor?.setBackground(background, isDark: isDarkBackground ?? false)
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
        var reloaded: [String] = []
        var skipped: [String] = []
        for id in ids {
            guard let panel = panels[id],
                  let editor = panel.editorView else { continue }

            // 本地还有没落盘的输入 → 跳过，绝不覆盖用户正在打的内容。
            // force = true 用于归档这类「文件已被本程序正式改写」的场景。
            if !force, NoteStore.shared.hasPendingWrite(id) {
                skipped.append(id)
                continue
            }

            let disk = NoteStore.shared.load(id)
            if NoteStore.shared.lastWrittenContent(id) == disk { continue }

            editor.load(markdown: NoteStore.toEditorForm(disk))
            reloaded.append(id)
        }
        if !skipped.isEmpty {
            onLog?("[sync] 跳过（有未保存输入）：\(skipped.joined(separator: ", "))")
        }
        if !reloaded.isEmpty {
            onLog?("[sync] 外部改动已同步：\(reloaded.joined(separator: ", "))")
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
        NoteStore.shared.rememberOpenNotes(Array(panels.keys).sorted())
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
        onLog?("[window] 关闭 \(w.noteID)，位置已记住")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let w = notification.object as? NotePanel else { return }
        markActive(w.noteID)
    }

    func windowDidMove(_ notification: Notification) {
        guard let w = notification.object as? NotePanel else { return }
        NoteStore.shared.saveFrame(w.frameForPersistence, for: w.noteID)
    }

    func windowDidResize(_ notification: Notification) {
        guard let w = notification.object as? NotePanel else { return }
        NoteStore.shared.saveFrame(w.frameForPersistence, for: w.noteID)
    }
}

private final class NoteNameDialog: NSPanel, NSTextFieldDelegate {
    typealias Submit = (String, @escaping (Result<String, Error>) -> Void) -> Void

    private static let width: CGFloat = 360
    private static let baseHeight: CGFloat = 126
    private static let inset: CGFloat = 20

    private let field: NSTextField
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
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
        field.placeholderString = "笔记名称"
        field.setAccessibilityLabel("笔记名称")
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
