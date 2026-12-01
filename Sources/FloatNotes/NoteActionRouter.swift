import AppKit

/// Menus retain the identity selected at their source, independent of the key window.
final class NoteActionRouter {
    static let shared = NoteActionRouter()

    enum Source { case panel, library }
    enum Action: String, Identifiable {
        case open, rename, appearance, edgeTab, history, teleprompter, pin, reveal, exportRTF, copyRichText, copyMarkdown, askSelection, trash

        var id: Self { self }
        var title: String {
            switch self {
            case .open: return L10n.text("打开")
            case .rename: return L10n.text("重命名…")
            case .appearance: return L10n.text("单篇外观…")
            case .history: return L10n.text("这篇的修改记录…")
            case .teleprompter: return L10n.text("进入会议提词…")
            case .edgeTab: return L10n.text("侧边索引标签…")
            case .pin: return L10n.text("保持置顶")
            case .reveal: return L10n.text("在访达中显示")
            case .exportRTF: return L10n.text("导出 RTF…")
            case .copyRichText: return L10n.text("复制为富文本")
            case .copyMarkdown: return L10n.text("复制为 Markdown")
            case .askSelection: return L10n.text("用选中文字问 AI…")
            case .trash: return L10n.text("移入废纸篓…")
            }
        }
    }

    struct TargetUnavailable: LocalizedError {
        var errorDescription: String? { L10n.text("这篇笔记的文件已变更，请重新打开菜单。") }
    }

    private final class Command: NSObject {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func invoke() { handler() }
    }

    private let store = NoteStore.shared
    private var manager: NoteWindowManager { .shared }

    func actions(for source: Source) -> [Action] {
        var actions: [Action] = [.open, .rename, .appearance, .history, .teleprompter]
        if EdgeTabs.shared.isStarted { actions.append(.edgeTab) }
        if source == .panel {
            actions += [.pin, .reveal, .exportRTF, .copyRichText, .copyMarkdown]
            if Settings.shared.aiEnabled { actions.append(.askSelection) }
        } else { actions.append(.reveal) }
        actions.append(.trash)
        return actions
    }

    func title(for action: Action, identity: NoteAppearanceIdentity) -> String {
        guard action == .edgeTab else { return action.title }
        return EdgeTabs.shared.noteTab(for: identity) == nil ? L10n.text("设为侧边索引标签…") : L10n.text("管理侧边索引标签…")
    }

    func menu(for identity: NoteAppearanceIdentity, title: String, source: Source,
              anchor: NSView, rect: NSRect) -> NSMenu {
        let menu = NSMenu()
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return menu }
        menu.autoenablesItems = false
        let scope = NSMenuItem(title: L10n.text("\(title) · 仅这篇"), action: nil, keyEquivalent: "")
        scope.isEnabled = false
        menu.addItem(scope)
        menu.addItem(.separator())
        for action in actions(for: source) {
            if action == .trash { menu.addItem(.separator()) }
            let item = NSMenuItem(title: self.title(for: action, identity: identity), action: #selector(Command.invoke), keyEquivalent: "")
            let command = Command { [weak self, weak anchor] in
                guard let anchor else { return }
                self?.perform(action, for: identity, anchor: anchor, rect: rect)
            }
            item.representedObject = command
            item.target = command
            if action == .pin {
                let panel = editablePanel(for: identity)
                item.state = panel?.isPinnedOnTop == true ? .on : .off
                item.isEnabled = panel?.isInEdgePage == false
            }
            menu.addItem(item)
            if action == .edgeTab, EdgeTabs.shared.noteTab(for: identity) != nil {
                MainActor.assumeIsolated {
                    if let scope = EdgeTabs.shared.appScopeMenu(for: identity) { menu.addItem(scope) }
                }
            }
        }
        return menu
    }

    func perform(_ action: Action, for identity: NoteAppearanceIdentity, anchor: NSView, rect: NSRect,
                 onRename: @escaping (String) -> Void = { _ in }) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        guard let id = store.resolveAppearanceIdentity(identity), !manager.isChangingNotesDirectory,
              let parent = anchor.window else {
            showUnavailable()
            return
        }
        switch action {
        case .open:
            if let panel = manager.panel(for: id), panel.noteAppearanceIdentity != identity {
                showUnavailable()
                return
            }
            if manager.open(id, createIfMissing: false) == nil { showUnavailable() }
        case .rename:
            manager.promptRenameNote(id, attachedTo: parent, identity: identity, completion: onRename)
        case .appearance:
            showAppearance(for: identity, title: id, anchor: anchor, rect: rect)
        case .history:
            LibraryOperations.shared.showHistory(target: id)
        case .teleprompter:
            MainActor.assumeIsolated { TeleprompterCoordinator.shared.openNote(identity) }
        case .edgeTab:
            EdgeTabs.shared.configure(identity, anchor: anchor)
        case .pin:
            guard let panel = editablePanel(for: identity) else { showUnavailable(); return }
            panel.setPinnedOnTop(!panel.isPinnedOnTop)
        case .reveal:
            guard store.flushPendingWrite(for: id) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([store.url(for: id)])
        case .exportRTF, .copyRichText:
            guard editablePanel(for: identity) != nil else { showUnavailable(); return }
            manager.requestHTML(for: id) { [weak self] html in
                guard let self, self.store.resolveAppearanceIdentity(identity) == id else {
                    self?.showUnavailable()
                    return
                }
                if action == .copyRichText {
                    guard let html else { return }
                    let plain = NoteExporter.plainText(fromHTML: html) ?? self.store.load(id)
                    NoteExporter.copyRichText(html: html, plainFallback: plain)
                    return
                }
                guard let html, let data = NoteExporter.rtfData(fromHTML: html) else {
                    CaptureToast.shared.show(L10n.text("暂时无法导出这篇笔记"), accent: .systemOrange)
                    return
                }
                _ = NoteExporter.write(data, suggestedName: id, type: "rtf")
            }
        case .copyMarkdown:
            guard store.flushPendingWrite(for: id) else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(store.load(id), forType: .string)
        case .askSelection:
            guard Settings.shared.aiEnabled, let editor = editablePanel(for: identity)?.editorView else {
                showUnavailable()
                return
            }
            editor.evaluate("window.FloatNotes?.askSelectedText() === true") { result in
                if result as? Bool != true {
                    CaptureToast.shared.show(L10n.text("请先选中文字"), accent: .systemGray)
                }
            }
        case .trash:
            let dialog = NSAlert()
            dialog.alertStyle = .warning
            dialog.messageText = L10n.text("移入废纸篓「\(id)」？")
            dialog.informativeText = L10n.text("可从悬页的修改记录撤销本次删除。")
            dialog.addButton(withTitle: L10n.text("移入废纸篓"))
            dialog.addButton(withTitle: L10n.text("取消"))
            guard parent.attachedSheet == nil else { return }
            dialog.beginMeetingSensitiveSheet(for: parent) { [weak self] response in
                guard let self, response == .alertFirstButtonReturn else { return }
                guard self.store.resolveAppearanceIdentity(identity) == id else {
                    self.showUnavailable()
                    return
                }
                self.manager.moveNoteToTrash(id, identity: identity) { result in
                    if case .failure(let error) = result {
                        CaptureToast.shared.show(error.localizedDescription, accent: .systemRed)
                    }
                }
            }
        }
    }

    private func editablePanel(for identity: NoteAppearanceIdentity) -> NotePanel? {
        guard let id = store.resolveAppearanceIdentity(identity), let panel = manager.panel(for: id),
              panel.noteAppearanceIdentity == identity else { return nil }
        return panel
    }

    private func showAppearance(for identity: NoteAppearanceIdentity, title: String, anchor: NSView, rect: NSRect) {
        guard let initial = store.appearanceOverrides(for: identity) else { showUnavailable(); return }
        NoteAppearancePopover.shared.show(relativeTo: rect, of: anchor, targetTitle: title, initial: initial,
            defaults: Self.rawDefaults(Settings.shared.noteAppearanceDefaults),
            onPreview: { [weak self] draft in
                self?.manager.previewNoteAppearance(for: identity, overrides: draft)
            },
            onCommit: { [weak self] edit in
                guard let self, let current = self.store.appearanceOverrides(for: identity) else {
                    self?.showUnavailable()
                    return false
                }
                do {
                    try self.store.setAppearanceOverrides(edit.applying(to: current), for: identity)
                    self.manager.previewNoteAppearance(for: identity)
                    return true
                } catch {
                    CaptureToast.shared.show(error.localizedDescription, accent: .systemRed)
                    return false
                }
            },
            onClose: { [weak self] in self?.manager.previewNoteAppearance(for: identity) },
            openDefaults: { [weak self, weak anchor] in
                if let anchor { self?.showAppearanceDefaults(anchor: anchor, rect: rect, previewing: identity) }
            })
    }

    func showAppearanceDefaults(anchor: NSView, rect: NSRect, previewing identity: NoteAppearanceIdentity? = nil) {
        let current = Self.rawDefaults(Settings.shared.noteAppearanceDefaults)
        NoteAppearancePopover.shared.show(relativeTo: rect, of: anchor, targetTitle: L10n.text("默认外观"),
            initial: current, defaults: current, isDefaults: true,
            onPreview: { [weak self] draft in
                if let identity { self?.manager.previewNoteAppearance(for: identity, defaults: draft.map(Self.defaults)) }
            },
            onCommit: { [weak self] edit in
                let live = Self.rawDefaults(Settings.shared.noteAppearanceDefaults)
                Settings.shared.noteAppearanceDefaults = Self.defaults(edit.applying(to: live))
                if let identity { self?.manager.previewNoteAppearance(for: identity) }
                return true
            },
            onClose: { [weak self] in
                if let identity { self?.manager.previewNoteAppearance(for: identity) }
            })
    }

    private static func rawDefaults(_ values: NoteAppearance.Defaults) -> NoteAppearanceOverrides {
        .init(background: values.background, theme: values.theme, opacity: values.opacity)
    }

    private static func defaults(_ values: NoteAppearanceOverrides) -> NoteAppearance.Defaults {
        .init(background: values.background ?? "none", theme: values.theme ?? "auto", opacity: values.opacity ?? 1)
    }

    private func showUnavailable() {
        CaptureToast.shared.show(TargetUnavailable().localizedDescription, accent: .systemOrange)
    }
}
