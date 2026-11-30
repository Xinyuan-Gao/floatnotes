import AppKit

/// 多笔记窗口管理：新建 / 打开 / 关闭 / 位置记忆 / 层级 / 全部收起 / 会话恢复。
final class NoteWindowManager: NSObject, NSWindowDelegate {

    static let shared = NoteWindowManager()

    private var panels: [String: NotePanel] = [:]
    private var cascadeIndex = 0
    private(set) var hiddenAll = false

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

    /// 当前获得键盘焦点的笔记（菜单里的「当前笔记」操作指向它）
    private(set) var keyNoteID: String?

    /// 有焦点就用焦点笔记，否则用最近打开的那个
    var activeNoteID: String? {
        if let k = keyNoteID, panels[k] != nil { return k }
        return panels.keys.sorted().last
    }

    // MARK: - 打开

    @discardableResult
    func open(_ id: String, focus: Bool = true, prefill: String? = nil) -> NotePanel {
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
        panel.title = id

        let editor = WebEditorView(frame: .zero)
        editor.setFontSize(Settings.shared.noteFontSize)
        editor.setFontFamily(FontCatalog.css(for: Settings.shared.noteFontFamily))
        editor.onLog = { [weak self] msg in self?.onLog?(msg) }
        editor.onReady = { [weak self, weak editor, weak panel] in
            guard let self, let editor, let panel, self.panels[id] === panel else { return }
            // 磁盘上的相对附件路径由编辑器通过 floatnotes:// 加载。
            editor.load(markdown: NoteStore.toEditorForm(prefill ?? store.load(id)))
            editor.setFontSize(Settings.shared.noteFontSize)
            editor.setFontFamily(FontCatalog.css(for: Settings.shared.noteFontFamily))
            self.applyAppearance(to: panel, editor: editor)
            NotificationCenter.default.post(name: .floatNotesEditorReady, object: nil)
        }
        editor.onChange = { markdown in
            NoteStore.shared.scheduleSave(id, markdown: markdown)
        }
        panel.attachEditor(editor)
        applyAppearance(to: panel, editor: nil)

        panels[id] = panel
        panel.orderFrontRegardless()
        if focus { panel.makeKey() }

        rememberSession()
        onLog?("[window] 新建窗口 \(id) | level=\(currentLevel.rawValue) "
             + "| 当前共 \(panels.count) 个")
        return panel
    }

    func newNote() {
        // 建文件这件事已经收进 open() 里统一做了 ——
        // 之前只有这条路径建文件，启动自带的窗口不建，才出了「那个窗口存不住」的问题。
        open(NoteStore.shared.newNoteID())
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
    }

    func closeAll() {
        NoteStore.shared.flush()
        for p in Array(panels.values) {
            removePanel(p)
            p.delegate = nil
            p.close()
        }
        rememberSession()
    }

    func closeAfterSaving(_ id: String, completion: @escaping (Bool) -> Void = { _ in }) {
        guard let panel = panels[id] else { completion(true); return }
        saveBeforeClosing(panel) { [weak self] saved in
            if saved, self?.panels[id] === panel { panel.close() }
            completion(saved)
        }
    }

    /// 退出时先保存每个编辑器，同时保留打开的笔记供下次恢复。
    func saveBeforeQuitting(completion: @escaping (Bool) -> Void) {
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
                    panel.editorView?.resumeEditingAfterCloseFailure()
                }
            }
            completion(allSaved)
        }
    }

    private func saveBeforeClosing(_ panel: NotePanel, completion: @escaping (Bool) -> Void) {
        let id = panel.noteID
        let store = NoteStore.shared
        guard let editor = panel.editorView else {
            completion(store.flushPendingWrite(for: id))
            return
        }
        editor.snapshotForClose { [weak self, weak panel, weak editor] ready, markdown in
            guard let panel, self?.panels[id] === panel else { completion(true); return }
            guard ready else {
                editor?.resumeEditingAfterCloseFailure()
                CaptureToast.shared.show("「\(id)」保存未完成，请重试", accent: .systemRed)
                completion(false)
                return
            }
            if let markdown, store.hasPendingWrite(id) || NoteStore.toDiskForm(markdown) != store.load(id) {
                store.scheduleSave(id, markdown: markdown)
            }
            let saved = store.flushPendingWrite(for: id)
            if !saved { editor?.resumeEditingAfterCloseFailure() }
            completion(saved)
        }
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
        panel.editorView?.onChange = nil
        if keyNoteID == id { keyNoteID = nil }
        panels.removeValue(forKey: id)
    }

    // MARK: - 显隐 / 收起

    private func restoreVisibility() {
        guard hiddenAll else { return }
        hiddenAll = false
        for (_, p) in panels { p.orderFrontRegardless() }
    }

    func toggleAll() {
        hiddenAll.toggle()
        for (_, p) in panels {
            if hiddenAll { p.orderOut(nil) } else { p.orderFrontRegardless() }
        }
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

    /// 层级与字号（设置变化时调用）
    func applySettings() {
        let lvl = currentLevel
        let fs = Settings.shared.noteFontSize
        let family = Settings.shared.noteFontFamily
        let fontCSS = FontCatalog.css(for: family)
        for panel in panels.values {
            if panel.isPinnedOnTop { panel.applyFloating(level: lvl) }
            panel.editorView?.setFontSize(fs)
            panel.editorView?.setFontFamily(fontCSS)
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
        NoteStore.shared.rememberOpenNotes(Array(panels.keys).sorted())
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
        onLog?("[window] 关闭 \(w.noteID)，位置已记住")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let w = notification.object as? NotePanel else { return }
        keyNoteID = w.noteID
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

extension Notification.Name {
    static let floatNotesEditorReady = Notification.Name("floatNotesEditorReady")
}
