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
            // AppKit may commit the same search value when the field resigns
            // focus. Only an actual filter change should end a range gesture.
            guard query != oldValue else { return }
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
    @Published private(set) var contentRevision = 0
    @Published private(set) var pinnedIDs: Set<String> = []
    @Published var previewedID: String?
    private var previewVersion: ReversibleOperation.FileVersion?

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
        let sorted = sort == .name ? filtered.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending } : filtered
        return sorted.filter { pinnedIDs.contains($0.id) } + sorted.filter { !pinnedIDs.contains($0.id) }
    }

    var visibleIDs: Set<String> { Set(visibleNotes.map(\.id)) }

    private func reconcileSelection() {
        batchSelection.reconcile(visible: visibleIDs)
        validatePreview()
    }

    func refreshPins() {
        do { pinnedIDs = Set(try NoteLibraryPinStore.shared.all().compactMap { NoteStore.shared.resolveAppearanceIdentity($0) }) }
        catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    func togglePin(_ note: LibraryNote, expectedIdentity: NoteAppearanceIdentity? = nil) {
        guard note.directory == NoteStore.shared.root, let identity = NoteStore.shared.appearanceIdentity(for: note.id),
              expectedIdentity == nil || expectedIdentity == identity else { return }
        do {
            try NoteLibraryPinStore.shared.set(!pinnedIDs.contains(note.id), for: identity)
            refreshPins()
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    func preview(_ id: String?) {
        guard let id else { previewedID = nil; previewVersion = nil; return }
        guard visibleIDs.contains(id),
              let snapshot = try? ReversibleOperationStore.snapshot(at: NoteStore.shared.url(for: id)),
              let version = snapshot.version else { return }
        previewVersion = version
        previewedID = id
    }

    private func validatePreview() {
        if let id = previewedID, !visibleIDs.contains(id) ||
            (try? ReversibleOperationStore.snapshot(at: NoteStore.shared.url(for: id)).version) != previewVersion {
            preview(nil)
        }
    }

    func reload() {
        contentRevision += 1
        pendingRead?.cancel()
        let directory = NoteStore.shared.root
        if directory != loadedDirectory {
            loadedDirectory = directory
            loaded = false
            notes = []
            selection = nil
            batchSelection.cancel()
            preview(nil)
            pinnedIDs = []
        }
        readRevision += 1
        let revision = readRevision
        let work = DispatchWorkItem { [weak self] in
            let entries = NoteStore.shared.allNotes().map { item in
                LibraryNote(id: item.id, content: item.content, modified: item.modified,
                            preview: NoteLibraryWindow.preview(of: item.content, title: item.id), directory: directory)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.readRevision == revision, NoteStore.shared.root == directory else { return }
                self.notes = entries
                self.refreshPins()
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
    @StateObject private var keyboard = LibraryKeyboardController()
    @ObservedObject private var deletionUndo = LibraryDeletionUndo.shared
    @AppStorage("libraryBackground") private var background = "none"
    @Environment(\.colorScheme) private var colorScheme
    @State private var appearanceShown = false
    @State private var hoveredID: String?
    @StateObject private var dragSelection = NoteLibraryDragController()

    var body: some View {
        let notes = model.visibleNotes
        VStack(spacing: 0) {
            toolbar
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
                                Divider().opacity(0.35).padding(.horizontal, 12)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .onChange(of: model.selection) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }
            Divider()
            HStack(spacing: 14) {
                Text(L10n.text("\(notes.count) 篇笔记"))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                    Text(L10n.text("已打开"))
                }
                Button { appearanceShown.toggle() } label: {
                    Image(systemName: "paintpalette")
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("目录外观"))
                .accessibilityLabel(L10n.text("目录外观"))
                .accessibilityIdentifier("LibraryAppearance")
                .popover(isPresented: $appearanceShown, arrowEdge: .bottom) {
                    LibraryAppearancePicker(selection: $background)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 22)
            .padding(.trailing, 12)
            .frame(height: 36)
        }
        .frame(minWidth: 490, minHeight: 320)
        .background { LibraryPaperSurface(key: background) }
        .background(LibraryKeyboardTarget(controller: keyboard, handle: handleListKey).accessibilityHidden(true))
        .overlay(alignment: .bottom) { deletionBanner.padding(.horizontal, 16).padding(.bottom, 44) }
        .overlay {
            if let id = model.previewedID, let note = notes.first(where: { $0.id == id }) {
                NoteLibraryPreview(title: id, markdown: note.content, directory: note.directory,
                    revision: model.contentRevision, close: closePreview)
            }
        }
        .background(LibrarySelectionDragHost(
            controller: dragSelection,
            context: { LibrarySelectionDragContext(ids: model.visibleNotes.map(\.id),
                revision: model.contentRevision, query: model.query, sort: model.sort.rawValue,
                directory: NoteStore.shared.root) },
            read: { model.batchSelection }, write: { model.batchSelection = $0 },
            allowed: { model.loaded && !model.isDeleting && MeetingPrivacyShield.allowsSensitivePresentation }
        ).accessibilityHidden(true))
        .onExitCommand {
            if model.previewedID != nil { closePreview() }
            else if model.batchSelection.isSelecting && !model.isDeleting { model.batchSelection.cancel() }
        }
        .onChange(of: model.batchSelection.isSelecting) { _, selecting in
            if selecting { model.preview(nil); keyboard.blur() }
        }
        .onAppear { searchFocused = true }
    }

    private var toolbar: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 620
            HStack(spacing: 6) {
                searchField
                if model.batchSelection.isSelecting {
                    selectionActions(compact: compact)
                } else {
                    Button(L10n.text("选择")) {
                        model.selection = nil
                        model.batchSelection.begin()
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 40, minHeight: 30)
                    .disabled(!model.loaded)
                    .help(L10n.text("选择笔记"))
                    .accessibilityIdentifier("LibraryBeginSelection")
                    Menu {
                        Picker(L10n.text("排序"), selection: $model.sort) {
                            ForEach(NoteLibraryModel.Sort.allCases) { sort in
                                Text(sort == .modified ? L10n.text("最近修改") : L10n.text("名称")).tag(sort)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .frame(width: 30, height: 30)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.text("笔记排序"))
                    .accessibilityLabel(L10n.text("笔记排序"))
                    Button(action: openToday) {
                        toolbarLabel(L10n.text("今日笔记"), symbol: "calendar", compact: compact)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("今日笔记"))
                    .accessibilityLabel(L10n.text("今日笔记"))
                    Button(action: create) {
                        toolbarLabel(L10n.text("新建笔记"), symbol: "plus", compact: compact)
                    }
                    .buttonStyle(.borderedProminent)
                    .help(L10n.text("新建笔记"))
                    .accessibilityLabel(L10n.text("新建笔记"))
                }
            }
            .font(.system(size: 12))
            .buttonStyle(.borderless)
            .disabled(model.isDeleting)
            .padding(.horizontal, 16)
            .frame(height: 56)
        }
        .frame(height: 56)
    }

    private func toolbarLabel(_ text: String, symbol: String, compact: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            if !compact { Text(text) }
        }
        .frame(minWidth: compact ? 24 : nil, minHeight: 26)
        .contentShape(Rectangle())
        .fixedSize()
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(L10n.text("搜索标题或正文"), text: $model.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(openSelected)
                .onKeyPress(.downArrow) { enterListNavigation(by: 1) }
                .onKeyPress(.upArrow) { enterListNavigation(by: -1) }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("清空搜索"))
            }
        }
        .frame(height: 20)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .frame(minWidth: 120, maxWidth: .infinity)
        .accessibilityIdentifier("LibrarySearch")
    }

    private func selectionActions(compact: Bool) -> some View {
        let allSelected = model.batchSelection.containsAll(model.visibleIDs)
        let allTitle = allSelected ? L10n.text("取消全选") : L10n.text("全选")
        return HStack(spacing: 6) {
            Button {
                model.batchSelection.toggleAll(model.visibleIDs)
            } label: {
                toolbarLabel(allTitle, symbol: allSelected ? "minus.circle" : "checkmark.circle", compact: compact)
            }
            .disabled(model.visibleIDs.isEmpty)
            .help(allTitle)
            .accessibilityLabel(allTitle)
            .accessibilityIdentifier("LibrarySelectAll")
            Text(L10n.text("已选 \(model.batchSelection.ids.count) 篇"))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityIdentifier("LibrarySelectionCount")
            Button(role: .destructive, action: deleteSelected) {
                toolbarLabel(L10n.text("删除"), symbol: "trash", compact: compact)
            }
            .foregroundStyle(model.batchSelection.ids.isEmpty ? Color.secondary : Color.red)
            .disabled(model.batchSelection.ids.isEmpty)
            .help(L10n.text("删除"))
            .accessibilityLabel(L10n.text("删除"))
            .accessibilityIdentifier("LibraryDeleteSelected")
            Button { model.batchSelection.cancel() } label: {
                toolbarLabel(L10n.text("取消"), symbol: "xmark", compact: compact)
            }
            .keyboardShortcut(.cancelAction)
            .help(L10n.text("取消选择（Esc）"))
            .accessibilityLabel(L10n.text("取消"))
            .accessibilityIdentifier("LibraryCancelSelection")
        }
        .buttonStyle(.plain)
        .fixedSize()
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
            } else {
                Text(L10n.text("试试其他关键词，或清空搜索"))
                    .foregroundStyle(.secondary)
                Button(L10n.text("清空搜索")) { model.query = ""; searchFocused = true }
                    .buttonStyle(.link)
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
                if model.batchSelection.isSelecting {
                    Image(systemName: model.batchSelection.ids.contains(note.id) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(model.batchSelection.ids.contains(note.id) ? Color.accentColor : .secondary.opacity(0.65))
                        .frame(width: 20)
                        .help(L10n.text("按住勾选区上下拖动可连续多选"))
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(note.id).lineLimit(1)
                        if model.pinnedIDs.contains(note.id) {
                            Image(systemName: "pin.fill").font(.system(size: 10))
                                .foregroundStyle(.secondary).accessibilityLabel(L10n.text("在目录置顶"))
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    if !note.preview.isEmpty {
                        HStack(spacing: 5) {
                            if NoteLibraryWindow.hasImage(note.content) {
                                Image(systemName: "photo").font(.system(size: 10))
                            }
                            Text(note.preview).lineLimit(1)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 10)
                if NoteLibraryWindow.hasImage(note.content) {
                    LibraryThumbnailView(markdown: note.content, root: note.directory, revision: model.contentRevision)
                        .accessibilityIdentifier("LibraryThumbnail.\(note.id)")
                }
                Text(Self.relativeDate.localizedString(for: note.modified, relativeTo: .now))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 52, alignment: .trailing)
                Circle()
                    .fill(isOpen ? Color.accentColor : .clear)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background((model.batchSelection.isSelecting ? model.batchSelection.ids.contains(note.id) : model.selection == note.id)
                        ? Color.accentColor.opacity(colorScheme == .dark ? 0.23 : 0.10)
                        : (hoveredID == note.id ? Color.primary.opacity(0.045) : .clear),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            if model.batchSelection.isSelecting {
                LibrarySelectionDragHandle(controller: dragSelection, id: note.id)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .onHover { inside in hoveredID = inside ? note.id : nil }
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
                Button(L10n.text(model.pinnedIDs.contains(note.id) ? "取消目录置顶" : "在目录置顶")) {
                    model.togglePin(note, expectedIdentity: identity)
                }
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

    private func closePreview() { model.preview(nil); keyboard.focus() }

    private func enterListNavigation(by delta: Int) -> KeyPress.Result {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() { return .ignored }
        guard !model.batchSelection.isSelecting, !model.isDeleting else { return .ignored }
        let result = moveSelection(by: delta)
        searchFocused = false
        keyboard.focus()
        return result
    }

    private func handleListKey(_ key: KeyEquivalent) -> KeyPress.Result {
        guard keyboard.isFocused else { return .ignored }
        if key == .escape {
            if model.previewedID != nil { closePreview() }
            else if model.batchSelection.isSelecting && !model.isDeleting { model.batchSelection.cancel() }
            return .handled
        }
        guard !model.batchSelection.isSelecting, !model.batchSelection.isDragging, !model.isDeleting else { return .ignored }
        if key == .space {
            if model.previewedID != nil { closePreview() }
            else if let id = model.selection { model.preview(id) }
            return .handled
        }
        if key == .return { model.preview(nil); openSelected(); return .handled }
        let wasPreviewing = model.previewedID != nil
        let result = moveSelection(by: key == .upArrow ? -1 : 1)
        if wasPreviewing { model.preview(model.selection) }
        return result
    }

    @ViewBuilder private var deletionBanner: some View {
        if let message = deletionUndo.currentMessage {
            HStack {
                Text(message).font(.caption).lineLimit(2)
                Button(L10n.text("修改记录")) { LibraryOperations.shared.showHistory() }
                Button { deletionUndo.dismiss() } label: { Image(systemName: "xmark") }
            }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        } else if let batch = deletionUndo.latest {
            HStack(spacing: 10) {
                Text(L10n.text("已删除 \(batch.items.count) 篇"))
                Button(L10n.text("撤销")) { deletionUndo.undoLatest() }
                    .disabled(deletionUndo.isUndoing || model.isDeleting)
                    .accessibilityIdentifier("LibraryUndoDeletion")
                Button { deletionUndo.dismiss() } label: { Image(systemName: "xmark") }
                    .disabled(deletionUndo.isUndoing)
            }
            .font(.system(size: 12)).padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityIdentifier("LibraryDeletionBanner")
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
        formatter.locale = Locale(identifier: L10n.languageTag)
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
            center.addObserver(forName: NoteWatcher.attachmentsDidChange, object: nil, queue: .main) { [weak self] note in
                guard let path = note.object as? String,
                      URL(fileURLWithPath: path).resolvingSymlinksInPath().path == NoteStore.shared.root.resolvingSymlinksInPath().path else { return }
                self?.reloadNotes()
            },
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
        let undoBatch = LibraryDeletionUndo.shared.beginBatch(targets: Set(targets.map(\.1)), root: directory)
        var deleted: Set<String> = []
        var failures: [(String, Error)] = []
        func next(_ index: Int) {
            guard index < targets.count else {
                LibraryDeletionUndo.shared.finishBatch(undoBatch)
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
            NoteWindowManager.shared.moveNoteToTrash(id, identity: identity, undoBatch: undoBatch) { result in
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

    static func hasImage(_ markdown: String) -> Bool {
        markdown.range(of: #"!\[[^\]]*\]\(|<img\b|<figure\b|blocknote[^\n]*image"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func preview(of markdown: String, title: String = "") -> String {
        let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let content: ArraySlice<Substring>
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            content = lines.suffix(from: end + 1)
        } else {
            content = lines[...]
        }
        var inFence = false
        var inComment = false
        for line in content {
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("<!--") { inComment = true }
            if inComment {
                if text.contains("-->") { inComment = false }
                continue
            }
            if text.hasPrefix("```") || text.hasPrefix("~~~") { inFence.toggle(); continue }
            guard !inFence, !text.isEmpty,
                  text.range(of: #"^(?:[\-*_]\s*){3,}$"#, options: .regularExpression) == nil else { continue }
            // Image syntax and BlockNote's HTML placeholders are implementation details.
            // Keep any adjoining human caption; fall back to an explicit image summary.
            text = text.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"(?i)<(?:figure|div)[^>]*data-content-type=["']image["'][^>]*>.*"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"^(?:>\s*)+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"^(?:#{1,6}|[-+*]|\d+[.)])\s+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"^\[[ xX]\]\s+"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>"#, with: "", options: .regularExpression)
            let rich = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            text = (rich.map { String($0.characters) } ?? text).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.localizedStandardCompare(title) != .orderedSame,
                  text.lowercased() != "image", text.lowercased() != "![image]",
                  !text.lowercased().hasPrefix("[image]"), !text.lowercased().contains("blocknote") else { continue }
            return String(text.prefix(120))
        }
        return hasImage(markdown) ? L10n.text("图片笔记") : ""
    }
}
