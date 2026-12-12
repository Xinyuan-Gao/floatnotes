import AppKit
import SwiftUI

private struct LibraryNote: Identifiable {
    let id: String
    let content: String
    let modified: Date
    let preview: String
    let directory: URL
}

private final class NoteLibraryModel: ObservableObject {
    enum Sort: String, CaseIterable, Identifiable {
        case modified = "最近修改"
        case name = "名称"

        var id: Self { self }
    }

    @Published var query = "" {
        didSet {
            selection = nil
            reconcileSelection()
        }
    }
    @Published var sort = Sort.modified
    @Published var selection: String?
    @Published var batchSelection = NoteLibrarySelection()
    @Published var isDeleting = false
    @Published private(set) var notes: [LibraryNote] = []
    @Published private(set) var opened: Set<String> = []
    @Published private(set) var loaded = false

    private let readQueue = DispatchQueue(label: "com.xy.floatnotes.library", qos: .userInitiated)
    private var pendingRead: DispatchWorkItem?
    private var readRevision = 0
    private var loadedDirectory: URL?

    var visibleNotes: [LibraryNote] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = key.isEmpty ? notes : notes.filter {
            $0.id.localizedStandardContains(key) || $0.content.localizedStandardContains(key)
                || $0.preview.localizedStandardContains(key)
        }
        if sort == .name {
            return filtered.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        }
        return filtered
    }

    var visibleIDs: Set<String> { Set(visibleNotes.map(\.id)) }

    private func reconcileSelection() {
        batchSelection.reconcile(visible: visibleIDs)
    }

    func reload() {
        pendingRead?.cancel()
        let directory = NoteStore.shared.root
        if directory != loadedDirectory {
            loadedDirectory = directory
            loaded = false
            notes = []
            selection = nil
            batchSelection.cancel()
        }
        readRevision += 1
        let revision = readRevision
        let work = DispatchWorkItem { [weak self] in
            let entries = NoteStore.shared.allNotes().map { item in
                LibraryNote(id: item.id, content: item.content, modified: item.modified,
                            preview: NoteLibraryWindow.preview(of: item.content), directory: directory)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.readRevision == revision, NoteStore.shared.root == directory else { return }
                self.notes = entries
                self.reconcileSelection()
                self.loaded = true
            }
        }
        pendingRead = work
        readQueue.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func refreshOpenNotes() {
        let manager = NoteWindowManager.shared
        opened = Set(manager.openIDs.filter { manager.panel(for: $0)?.isVisible == true })
    }
}

private struct NoteLibraryView: View {
    @ObservedObject var model: NoteLibraryModel
    let openToday: () -> Void
    let create: () -> Void
    let perform: (NoteActionRouter.Action, NoteAppearanceIdentity) -> Void
    let deleteSelected: () -> Void

    @FocusState private var searchFocused: Bool

    var body: some View {
        let notes = model.visibleNotes
        VStack(spacing: 0) {
            toolbar
            if model.batchSelection.isSelecting { selectionToolbar }
            Divider()
            if !model.loaded {
                ProgressView(L10n.text("正在读取笔记…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if notes.isEmpty {
                emptyState
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(notes) { note in
                                row(note)
                                Divider().padding(.leading, 42)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: model.selection) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }
            Divider()
            HStack {
                Text(L10n.text("\(notes.count) 篇笔记"))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(L10n.text("已打开"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 490, minHeight: 320)
        .background(Color(nsColor: .controlBackgroundColor))
        .onAppear { searchFocused = true }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                searchField
                selectionButton
                sortPicker
                creationButtons
            }
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    searchField
                    selectionButton
                    sortPicker
                }
                HStack {
                    Spacer()
                    creationButtons
                }
            }
        }
        .disabled(model.isDeleting)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(L10n.text("搜索标题或正文"), text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(openSelected)
                .onKeyPress(.downArrow) { moveSelection(by: 1) }
                .onKeyPress(.upArrow) { moveSelection(by: -1) }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("清空搜索"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .frame(minWidth: 132, maxWidth: .infinity)
    }

    private var selectionButton: some View {
        Button(L10n.text("选择")) {
            model.selection = nil
            model.batchSelection.begin()
        }
        .fixedSize()
        .disabled(model.batchSelection.isSelecting || !model.loaded)
        .accessibilityIdentifier("LibraryBeginSelection")
    }

    private var sortPicker: some View {
        Picker(L10n.text("排序"), selection: $model.sort) {
            ForEach(NoteLibraryModel.Sort.allCases) { sort in
                Text(sort == .modified ? L10n.text("最近修改") : L10n.text("名称")).tag(sort)
            }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(L10n.text("笔记排序"))
    }

    private var creationButtons: some View {
        HStack(spacing: 10) {
            Button(action: openToday) {
                Label(L10n.text("今日笔记"), systemImage: "calendar")
            }
            .fixedSize()

            Button(action: create) {
                Label(L10n.text("新建笔记"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
        }
    }

    private var selectionToolbar: some View {
        HStack(spacing: 12) {
            Button(model.batchSelection.containsAll(model.visibleIDs) ? L10n.text("取消全选") : L10n.text("全选")) {
                model.batchSelection.toggleAll(model.visibleIDs)
            }
            .disabled(model.visibleIDs.isEmpty)
            .accessibilityIdentifier("LibrarySelectAll")
            Text(L10n.text("已选 \(model.batchSelection.ids.count) 篇"))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("LibrarySelectionCount")
            Spacer(minLength: 0)
            Button(role: .destructive, action: deleteSelected) {
                Label(L10n.text("删除"), systemImage: "trash")
            }
            .disabled(model.batchSelection.ids.isEmpty)
            .accessibilityIdentifier("LibraryDeleteSelected")
            Button(L10n.text("取消")) { model.batchSelection.cancel() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("LibraryCancelSelection")
        }
        .font(.system(size: 12))
        .disabled(model.isDeleting)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var emptyState: some View {
        VStack(spacing: 9) {
            Image(systemName: model.query.isEmpty ? "note.text" : "magnifyingglass")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text(model.query.isEmpty ? L10n.text("还没有笔记") : L10n.text("没有匹配的笔记"))
                .font(.headline)
            if model.query.isEmpty {
                Text(L10n.text("点击「新建笔记」开始记录"))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ note: LibraryNote) -> some View {
        let isOpen = model.opened.contains(note.id)
        return Button {
            if model.batchSelection.isSelecting {
                model.batchSelection.toggle(note.id)
            } else {
                open(note)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: model.batchSelection.isSelecting
                      ? (model.batchSelection.ids.contains(note.id) ? "checkmark.square.fill" : "square") : "doc.text")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(model.batchSelection.ids.contains(note.id) ? Color.accentColor : .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(note.id)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(note.preview)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                Text(Self.relativeDate.localizedString(for: note.modified, relativeTo: .now))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Circle()
                    .fill(isOpen ? Color.accentColor : .clear)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background((model.batchSelection.isSelecting ? model.batchSelection.ids.contains(note.id) : model.selection == note.id)
                        ? Color.accentColor.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isDeleting)
        .accessibilityLabel(note.id)
        .accessibilityIdentifier("LibraryNote.\(note.id)")
        .accessibilityValue(model.batchSelection.isSelecting
                            ? (model.batchSelection.ids.contains(note.id) ? L10n.text("已选择") : L10n.text("未选择"))
                            : (isOpen ? L10n.text("已打开") : L10n.text("未打开")))
        .accessibilityHint(note.preview)
        .contextMenu {
            if !model.batchSelection.isSelecting, !model.isDeleting, note.directory == NoteStore.shared.root,
               let identity = NoteStore.shared.appearanceIdentity(for: note.id) {
                Text(L10n.text("\(note.id) · 仅这篇"))
                Divider()
                ForEach(NoteActionRouter.shared.actions(for: .library)) { action in
                    Button(NoteActionRouter.shared.title(for: action, identity: identity), role: action == .trash ? .destructive : nil) {
                        if action == .open { model.selection = note.id }
                        perform(action, identity)
                    }
                }
            }
        }
    }

    private func openSelected() {
        guard !model.batchSelection.isSelecting, !model.isDeleting else { return }
        let notes = model.visibleNotes
        if let note = notes.first(where: { $0.id == model.selection }) ?? notes.first {
            open(note)
        }
    }

    private func open(_ note: LibraryNote) {
        guard note.directory == NoteStore.shared.root,
              let identity = NoteStore.shared.appearanceIdentity(for: note.id) else { return }
        model.selection = note.id
        perform(.open, identity)
    }

    private func moveSelection(by delta: Int) -> KeyPress.Result {
        let notes = model.visibleNotes
        guard !notes.isEmpty else { return .ignored }
        let current = notes.firstIndex { $0.id == model.selection }
        let next = current.map { min(max($0 + delta, notes.startIndex), notes.endIndex - 1) } ?? 0
        model.selection = notes[next].id
        return .handled
    }

    private static let relativeDate: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateTimeStyle = .named
        return formatter
    }()
}

final class NoteLibraryWindow {
    static let shared = NoteLibraryWindow()
    private let model = NoteLibraryModel()
    private var window: NSWindow?
    private var openToday: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NoteStore.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.reloadNotes()
            },
            center.addObserver(forName: NoteWindowManager.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.model.refreshOpenNotes()
            },
        ]
    }

    func show(openToday: @escaping () -> Void) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        self.openToday = openToday
        let window = self.window ?? makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.refreshOpenNotes()
        reloadNotes()
    }

    func reloadNotes() {
        guard window?.isVisible == true else { return }
        model.reload()
    }

    private func makeWindow() -> NSWindow {
        let view = NoteLibraryView(
            model: model,
            openToday: { [weak self] in self?.openToday?() },
            create: { [weak self] in
                guard let window = self?.window else { return }
                NoteWindowManager.shared.promptNewNote(attachedTo: window)
            },
            perform: { [weak self] action, identity in
                guard let self, let anchor = self.window?.contentView else { return }
                let rect = NSRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 1, height: 1)
                NoteActionRouter.shared.perform(action, for: identity, anchor: anchor, rect: rect) { [weak self] newID in
                    self?.model.selection = newID
                    self?.reloadNotes()
                }
            },
            deleteSelected: { [weak self] in self?.confirmDeleteSelected() }
        )
        let window = MeetingSensitiveWindow(contentViewController: NSHostingController(rootView: view))
        window.title = L10n.text("笔记目录")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.minSize = NSSize(width: 490, height: 350)
        window.setContentSize(NSSize(width: 680, height: 460))
        window.level = .normal
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("FloatNotes.NoteLibrary")
        self.window = window
        return window
    }

    private func confirmDeleteSelected() {
        guard let generation = MeetingPrivacyShield.presentationGeneration, !model.isDeleting,
              let window, window.attachedSheet == nil else { return }
        let store = NoteStore.shared
        let directory = store.root
        let selected = model.visibleNotes.filter { model.batchSelection.ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        let targets = selected.compactMap { note -> (String, NoteAppearanceIdentity)? in
            guard note.directory == directory, let identity = store.appearanceIdentity(for: note.id) else { return nil }
            return (note.id, identity)
        }
        guard targets.count == selected.count else {
            CaptureToast.shared.show(NoteActionRouter.TargetUnavailable().localizedDescription, accent: .systemOrange)
            reloadNotes()
            return
        }
        let dialog = NSAlert()
        dialog.alertStyle = .warning
        dialog.messageText = L10n.text("删除所选的 \(targets.count) 篇笔记？")
        dialog.informativeText = L10n.text("将逐篇移入废纸篓，已打开的笔记会先保存并关闭。可从悬页的修改记录逐篇撤销。")
        dialog.addButton(withTitle: L10n.text("删除 \(targets.count) 篇"))
        dialog.addButton(withTitle: L10n.text("取消"))
        model.isDeleting = true
        // Always release the UI gate, even if privacy protection cancels this sheet.
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard MeetingPrivacyShield.presentationGeneration == generation, response == .alertFirstButtonReturn else {
                self.model.isDeleting = false
                return
            }
            self.delete(targets, directory: directory)
        }
    }

    /// Use exactly the single-note save/trash/close gate. Keep failures selected and
    /// continue with the remaining targets; identities prevent deleting a replacement or another library.
    private func delete(_ targets: [(String, NoteAppearanceIdentity)], directory: URL) {
        var deleted: Set<String> = []
        var failures: [(String, Error)] = []
        func next(_ index: Int) {
            guard index < targets.count else {
                model.isDeleting = false
                if NoteStore.shared.root == directory { model.batchSelection.removeDeleted(deleted) }
                reloadNotes()
                guard !failures.isEmpty else { return }
                let dialog = NSAlert()
                dialog.alertStyle = .warning
                dialog.messageText = L10n.text("已删除 \(deleted.count) 篇，\(failures.count) 篇未能删除")
                dialog.informativeText = failures.prefix(8).map { "「\($0.0)」：\($0.1.localizedDescription)" }.joined(separator: "\n")
                dialog.addButton(withTitle: L10n.text("好"))
                if let window, window.attachedSheet == nil { dialog.beginMeetingSensitiveSheet(for: window) { _ in } }
                return
            }
            let (id, identity) = targets[index]
            guard NoteStore.shared.root == directory else {
                failures.append(contentsOf: targets[index...].map { ($0.0, NoteStore.FileChangeError.directoryChanged) })
                next(targets.count)
                return
            }
            NoteWindowManager.shared.moveNoteToTrash(id, identity: identity) { result in
                switch result {
                case .success: deleted.insert(id)
                case .failure(let error): failures.append((id, error))
                }
                // Closed notes complete synchronously. Yield between notes without growing the stack.
                DispatchQueue.main.async { next(index + 1) }
            }
        }
        next(0)
    }

    static func preview(of markdown: String) -> String {
        let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let content: ArraySlice<Substring>
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            content = lines.suffix(from: end + 1)
        } else {
            content = lines[...]
        }
        for line in content {
            var text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("```"), !text.hasPrefix("~~~"),
                  text.range(of: #"^(?:[\-*_]\s*){3,}$"#, options: .regularExpression) == nil else { continue }
            text = text.replacingOccurrences(of: #"^(?:>\s*)+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"^(?:#{1,6}|[-+*]|\d+[.)])\s+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"^\[[ xX]\]\s+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>"#, with: "", options: .regularExpression)
            let rich = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            text = (rich.map { String($0.characters) } ?? text).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return String(text.prefix(120)) }
        }
        return L10n.text("空白笔记")
    }
}
