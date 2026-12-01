import AppKit
import SwiftUI

struct DraftInboxContext {
    let libraryID: UUID
    let store: DraftLifecycleStore
    let topics: () -> [String]
    let attachmentURL: (String) -> URL?
    let protections: (DraftRecord) -> Set<DraftProtectionReason>
    let create: (DraftRecord) throws -> Void
    let mutate: (DraftRecord, DraftCommand) throws -> Void
    let archive: (DraftRecord, DraftEdit, DraftArchiveChoice, NSWindow,
                  @escaping (Result<String, Error>) -> Void) -> Void
    let autoTrash: () -> Bool
    let setAutoTrash: (Bool) -> Void
}

@MainActor
final class DraftInboxWindow: NSObject, NSWindowDelegate {
    static let shared = DraftInboxWindow()
    private var window: NSWindow?
    private var sessions: [UUID: DraftInboxSession] = [:]
    private var visibleLibraryID: UUID?

    var hasUnsavedEdits: Bool { sessions.values.contains { !$0.working.isEmpty } }

    func activelyEditing(libraryID: UUID, id: UUID) -> Bool {
        sessions[libraryID]?.working[id] != nil
    }

    func unsavedAttachments(libraryID: UUID) -> Set<String> {
        guard let model = sessions[libraryID] else { return [] }
        return model.working.values.reduce(into: Set<String>()) { refs, edit in
            refs.formUnion(DraftAttachmentReferences.inMarkdown(edit.value.body))
            for asset in edit.value.assets { refs.formUnion(asset.allFilenames) }
        }
    }

    func hideForLibraryChange() {
        window?.orderOut(nil)
        visibleLibraryID = nil
    }

    func refresh(libraryID: UUID) {
        sessions[libraryID]?.reload()
    }

    func show(_ context: DraftInboxContext) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        let session: DraftInboxSession
        if let existing = sessions[context.libraryID] {
            session = existing
            session.context = context
        } else {
            session = DraftInboxSession(context: context)
            sessions[context.libraryID] = session
        }
        let panel: NSWindow
        if let existing = window {
            panel = existing
        } else {
            panel = MeetingSensitiveWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            panel.title = L10n.text("草稿与待整理")
            panel.minSize = NSSize(width: 760, height: 540)
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.center()
            window = panel
        }
        if visibleLibraryID != context.libraryID || panel.contentViewController == nil {
            panel.contentViewController = NSHostingController(rootView: DraftInboxView(model: session))
            visibleLibraryID = context.libraryID
        }
        session.window = panel
        session.reload()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

@MainActor
private final class DraftInboxSession: ObservableObject {
    struct WorkingEdit {
        let original: DraftRecord
        var value: DraftEdit
    }

    @Published private(set) var records: [DraftRecord] = []
    @Published private(set) var topicNames: [String] = []
    @Published var selection: UUID? {
        didSet { if selection != oldValue { refreshTrashProtection() } }
    }
    @Published var filter: DraftInboxFilter = .inbox
    @Published var message: String?
    @Published private(set) var busy = false
    @Published private(set) var autosort = false
    @Published private(set) var trashProtection: Set<DraftProtectionReason> = []
    @Published private(set) var working: [UUID: WorkingEdit] = [:]
    @Published private var labelsBeingTyped: [UUID: String] = [:]

    weak var window: NSWindow?
    var context: DraftInboxContext

    init(context: DraftInboxContext) { self.context = context }

    var visible: [DraftRecord] {
        records.filter {
            switch filter {
            case .inbox: return $0.state == .temporary || $0.state == .pending
            case .kept: return $0.state == .kept
            case .archived: return $0.state == .archived
            case .trash: return $0.state == .trash
            }
        }
    }

    var selected: DraftRecord? {
        guard let selection else { return nil }
        return visible.first { $0.id == selection }
    }

    var orphaned: [WorkingEdit] {
        let diskIDs = Set(records.map(\.id))
        return working.values.filter { !diskIDs.contains($0.original.id) }
            .sorted { $0.original.capturedAt < $1.original.capturedAt }
    }

    func setFilter(_ value: DraftInboxFilter) {
        filter = value
        if selected == nil { selection = visible.first?.id }
        refreshTrashProtection()
    }

    private func refreshTrashProtection() {
        trashProtection = selected.flatMap { $0.state == .trash ? context.protections($0) : nil } ?? []
    }

    func reload() {
        do {
            records = try context.store.entries(in: context.libraryID)
            topicNames = context.topics()
            autosort = context.autoTrash()
            if selected == nil { selection = visible.first?.id }
            refreshTrashProtection()
        } catch {
            message = error.localizedDescription
        }
    }

    func updateAutoTrash(_ enabled: Bool) {
        context.setAutoTrash(enabled)
        autosort = context.autoTrash()
    }

    func makeDraft() {
        do {
            let draft = DraftRecord(libraryID: context.libraryID, title: "临时草稿", body: "")
            try context.create(draft)
            filter = .inbox
            reload()
            selection = draft.id
        } catch {
            message = error.localizedDescription
        }
    }

    func edit(of draft: DraftRecord) -> DraftEdit {
        working[draft.id]?.value ?? draft.edit
    }

    func binding<T>(for draft: DraftRecord, field: WritableKeyPath<DraftEdit, T>) -> Binding<T> {
        Binding(get: { self.edit(of: draft)[keyPath: field] }, set: { updated in
            let original = self.working[draft.id]?.original ?? draft
            var value = self.edit(of: draft)
            value[keyPath: field] = updated
            self.put(draft: original, edit: value)
        })
    }

    private func put(draft: DraftRecord, edit: DraftEdit) {
        if draft.edit == edit {
            working.removeValue(forKey: draft.id)
        } else {
            working[draft.id] = WorkingEdit(original: draft, value: edit)
        }
    }

    func labelText(for draft: DraftRecord) -> String {
        labelsBeingTyped[draft.id] ?? edit(of: draft).aiLabels.joined(separator: "，")
    }

    func setLabels(for draft: DraftRecord, from text: String) {
        labelsBeingTyped[draft.id] = text
        var edit = edit(of: draft)
        edit.aiLabels = text.components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        put(draft: working[draft.id]?.original ?? draft, edit: edit)
    }

    func archive(_ draft: DraftRecord, to choice: DraftArchiveChoice) {
        guard !busy, let window else { return }
        let original = working[draft.id]?.original ?? draft
        busy = true
        context.archive(original, edit(of: draft), choice, window) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                switch result {
                case .success(let title):
                    self.clearWorking(draft.id)
                    self.reload()
                    self.message = L10n.text("已归档至「\(title)」")
                case .failure(let error):
                    self.message = error.localizedDescription
                }
            }
        }
    }

    func save(_ draft: DraftRecord) {
        let original = working[draft.id]?.original ?? draft
        execute(original, .save(edit(of: draft)), clearWorking: true)
    }

    func execute(_ draft: DraftRecord, _ command: DraftCommand, clearWorking: Bool = false) {
        do {
            try context.mutate(draft, command)
            if clearWorking { self.clearWorking(draft.id) }
            reload()
        } catch {
            message = error.localizedDescription
        }
    }

    func saveCopy(_ edit: WorkingEdit) {
        do {
            let value = edit.value
            let title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let copy = DraftRecord(libraryID: context.libraryID, title: title.isEmpty ? "草稿副本" : title + "（副本）",
                                   body: value.body, assets: value.assets, source: value.source,
                                   aiLabels: value.aiLabels, isAIGenerated: value.isAIGenerated)
            try context.create(copy)
            clearWorking(edit.original.id)
            filter = .inbox
            reload()
            selection = copy.id
        } catch {
            message = error.localizedDescription
        }
    }

    private func clearWorking(_ id: UUID) {
        working.removeValue(forKey: id)
        labelsBeingTyped.removeValue(forKey: id)
    }

    func purge(_ draft: DraftRecord) {
        guard let window, window.attachedSheet == nil,
              DraftLifecycle.canPurge(draft, now: Date(), protection: context.protections(draft)) else { return }
        let first = NSAlert()
        first.alertStyle = .warning
        first.messageText = L10n.text("永久清理草稿「\(draft.title)」？")
        first.informativeText = L10n.text("草稿将在清理后从废纸篓移除。仍被引用的附件由附件保护规则保留。")
        first.addButton(withTitle: L10n.text("继续核对"))
        first.addButton(withTitle: L10n.text("取消"))
        first.beginMeetingSensitiveSheet(for: window) { [weak self] firstResult in
            guard let self, firstResult == .alertFirstButtonReturn else { return }
            let second = NSAlert()
            second.alertStyle = .critical
            second.messageText = L10n.text("确认永久清理「\(draft.title)」")
            second.informativeText = L10n.text("这一步无法通过草稿废纸篓恢复。")
            second.addButton(withTitle: L10n.text("取消"))
            second.addButton(withTitle: L10n.text("永久清理"))
            DispatchQueue.main.async {
                second.beginMeetingSensitiveSheet(for: window) { result in
                    guard let permit = DraftLifecycle.authorizeCleanup(draft, now: Date(),
                                                                        protection: self.context.protections(draft),
                                                                        firstConfirmed: true,
                                                                        secondConfirmed: result == .alertSecondButtonReturn) else { return }
                    self.execute(draft, .purge(permit), clearWorking: true)
                }
            }
        }
    }
}

private enum DraftInboxFilter: String, CaseIterable, Identifiable {
    case inbox = "待整理", kept = "已保留", archived = "已归档", trash = "废纸篓"

    var label: String {
        switch self {
        case .inbox: return L10n.text("待整理")
        case .kept: return L10n.text("已保留")
        case .archived: return L10n.text("已归档")
        case .trash: return L10n.text("废纸篓")
        }
    }
    var id: Self { self }
}

private struct DraftInboxView: View {
    @ObservedObject var model: DraftInboxSession
    @State private var newTopic = false
    @State private var topic = ""

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                list.frame(minWidth: 225, idealWidth: 265, maxWidth: 360)
                Group {
                    if let selected = model.selected {
                        inspector(selected)
                    } else {
                        ContentUnavailableView(L10n.text("这个分类暂无草稿"), systemImage: "tray")
                    }
                }.frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            }
            if let message = model.message {
                Divider()
                HStack {
                    Text(message).textSelection(.enabled)
                    Spacer()
                    Button(L10n.text("关闭")) { model.message = nil }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.bar)
            }
        }
        .frame(minWidth: 760, minHeight: 540)
        .accessibilityIdentifier("WP06DraftInbox")
        .onChange(of: model.selection) { _, _ in
            newTopic = false
            topic = model.topicNames.first ?? ""
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker(L10n.text("分类"), selection: Binding(get: { model.filter }, set: { model.setFilter($0) })) {
                ForEach(DraftInboxFilter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 370)
            Spacer()
            Toggle(L10n.text("自动移入草稿废纸篓"),
                   isOn: Binding(get: { model.autosort }, set: { model.updateAutoTrash($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(L10n.text("开启后，待整理满 72 小时且无保护引用的草稿进入应用内可恢复废纸篓。"))
            Button(action: model.makeDraft) { Label(L10n.text("临时草稿"), systemImage: "plus") }
                .accessibilityIdentifier("WP06NewDraft")
            if !model.orphaned.isEmpty {
                Menu(L10n.text("恢复未保存副本")) {
                    ForEach(model.orphaned, id: \.original.id) { edit in
                        Button(edit.value.title) { model.saveCopy(edit) }
                    }
                }
            }
        }
        .padding(12)
    }

    private var list: some View {
        List(selection: $model.selection) {
            ForEach(model.visible) { draft in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.edit(of: draft).title).fontWeight(.medium).lineLimit(1)
                        if model.working[draft.id] != nil {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                .accessibilityLabel(L10n.text("有未保存修改"))
                        }
                    }
                    HStack(spacing: 6) {
                        Text(draft.state.label)
                        if !draft.assets.isEmpty {
                            Label(String(draft.assets.count), systemImage: "photo")
                        }
                        if draft.isAIGenerated { Text(L10n.text("AI 辅助")) }
                        Spacer(minLength: 0)
                    }.font(.caption2).foregroundStyle(.secondary)
                    if !draft.body.isEmpty {
                        Text(draft.body).lineLimit(2).foregroundStyle(.secondary).font(.caption)
                    }
                }
                .padding(.vertical, 3)
                .tag(draft.id)
            }
        }
        .listStyle(.sidebar)
    }

    private func inspector(_ draft: DraftRecord) -> some View {
        let editable = draft.state != .archived && draft.state != .trash && !model.busy
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L10n.text("标题"), text: model.binding(for: draft, field: \.title))
                        .font(.title2.weight(.medium))
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("WP06DraftTitle")
                    HStack {
                        Text(draft.state.label).foregroundStyle(.secondary)
                        if draft.capturedAt != .distantPast {
                            Text(draft.capturedAt, format: .dateTime.year().month().day().hour().minute())
                                .foregroundStyle(.secondary)
                        }
                        if let deadline = draft.deadline {
                            Text(deadlinePrefix(draft) + deadline.formatted(.dateTime.month().day().hour().minute()))
                                .foregroundStyle(.secondary)
                        }
                    }.font(.caption)
                }
                .disabled(!editable)
                if let working = model.working[draft.id], working.original.revision != draft.revision {
                    HStack {
                        Label(L10n.text("磁盘已有更新版本，正在显示你的修改"), systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        Button(L10n.text("恢复为副本")) { model.saveCopy(working) }
                    }.font(.callout)
                }
                TextEditor(text: model.binding(for: draft, field: \.body))
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 155)
                    .padding(7)
                    .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                    .disabled(!editable)
                    .accessibilityIdentifier("WP06DraftBody")
                assets(for: draft).disabled(!editable)
                sourceFields(draft).disabled(!editable)
                if let target = draft.archiveTarget {
                    Label(L10n.text("已归档至「\(target.noteID)」"), systemImage: "doc.richtext")
                        .font(.callout)
                } else if draft.state != .trash {
                    destination(draft).disabled(!editable)
                }
                footer(draft)
            }
            .padding(22)
        }
    }

    private func deadlinePrefix(_ draft: DraftRecord) -> String {
        switch draft.state {
        case .temporary: return L10n.text("进入待整理 ")
        case .pending: return L10n.text("待整理保护期至 ")
        case .trash: return L10n.text("最早可清理 ")
        case .kept, .archived: return ""
        }
    }

    @ViewBuilder private func assets(for draft: DraftRecord) -> some View {
        let edit = model.edit(of: draft)
        if !edit.assets.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("图像")).font(.headline)
                ForEach(Array(edit.assets.enumerated()), id: \.element.id) { index, asset in
                    HStack(spacing: 10) {
                        if let chosen = asset.selectedFilename, let url = model.context.attachmentURL(chosen),
                           let image = NSImage(contentsOf: url) {
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 80, height: 54)
                                .accessibilityLabel(L10n.text("草稿图像"))
                        } else {
                            Image(systemName: "photo").frame(width: 80, height: 54).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.text("图 \(asset.figureNumber ?? index + 1)") + (asset.caption.map { " · \($0)" } ?? ""))
                            Text(asset.selectedFilename ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if asset.redactedFilename != nil {
                            Toggle(L10n.text("使用脱敏版"), isOn: Binding(get: { asset.useRedacted }, set: { flag in
                                mutateAsset(draft, asset: asset) { $0?.useRedacted = flag }
                            })).toggleStyle(.checkbox)
                        }
                        Button(role: .destructive) { mutateAsset(draft, asset: asset) { $0 = nil } } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.borderless).help(L10n.text("从草稿移除该图"))
                    }
                    .padding(5)
                }
            }
        }
    }

    private func mutateAsset(_ draft: DraftRecord, asset: DraftAsset, change: (inout DraftAsset?) -> Void) {
        let assets = model.binding(for: draft, field: \.assets)
        var current = assets.wrappedValue
        guard let index = current.firstIndex(where: { $0.id == asset.id }) else { return }
        var edited: DraftAsset? = current[index]
        change(&edited)
        if let edited { current[index] = edited } else { current.remove(at: index) }
        assets.wrappedValue = current
    }

    private func sourceFields(_ draft: DraftRecord) -> some View {
        let source = model.binding(for: draft, field: \.source)
        return VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("来源与辅助标签")).font(.headline)
            if draft.capturedAt != .distantPast {
                Toggle(L10n.text("保留采集时间"), isOn: source.includeCapturedAt)
            }
            if let app = source.wrappedValue.appName {
                Toggle(L10n.text("保留来源应用 · \(app)"), isOn: source.includeApp)
            }
            if let web = source.wrappedValue.url {
                Toggle(isOn: source.includeURL) {
                    Text(L10n.text("保留来源网页 · \(web)")).lineLimit(1)
                }
            }
            TextField(L10n.text("辅助标签（用逗号分隔）"), text: Binding(
                get: { model.labelText(for: draft) },
                set: { model.setLabels(for: draft, from: $0) }
            ))
            if model.edit(of: draft).isAIGenerated {
                Label(L10n.text("AI 辅助生成"), systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func destination(_ draft: DraftRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("拟写入主题")).font(.headline)
            Picker(L10n.text("归档方式"), selection: $newTopic) {
                Text(L10n.text("追加至已有主题")).tag(false)
                Text(L10n.text("创建主题")).tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if newTopic {
                TextField(L10n.text("新主题名称"), text: $topic)
            } else {
                Picker(L10n.text("主题"), selection: $topic) {
                    if !model.topicNames.contains(topic) { Text(L10n.text("选择主题")).tag(topic) }
                    ForEach(model.topicNames, id: \.self) { Text($0).tag($0) }
                }.labelsHidden()
            }
            let title = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            Button(L10n.text("查看归档变更…")) { model.archive(draft, to: newTopic ? .create(title) : .append(title)) }
                .disabled(title.isEmpty || (!newTopic && !model.topicNames.contains(title)))
                .accessibilityIdentifier("WP06DraftArchive")
        }
        .onChange(of: newTopic) { _, enabled in topic = enabled ? "" : model.topicNames.first ?? "" }
    }

    private func footer(_ draft: DraftRecord) -> some View {
        let protected = draft.state == .trash ? model.trashProtection : []
        return VStack(alignment: .leading, spacing: 8) {
            if draft.state == .trash, !protected.isEmpty {
                Text(L10n.text("保护引用 · ") + protected.sorted { $0.rawValue < $1.rawValue }.map(\.label).joined(separator: "、"))
                    .foregroundStyle(.secondary).font(.callout)
            }
            HStack {
                if draft.state == .trash {
                    Button(L10n.text("恢复")) { model.execute(draft, .restore) }
                    if DraftLifecycle.canPurge(draft, now: Date(), protection: protected) {
                        Button(L10n.text("永久清理…"), role: .destructive) { model.purge(draft) }
                    }
                } else {
                    if draft.state != .archived {
                        Button(L10n.text("保存编辑")) { model.save(draft) }
                            .disabled(model.working[draft.id] == nil)
                            .accessibilityIdentifier("WP06DraftSave")
                    }
                    if draft.state == .temporary || draft.state == .pending {
                        Button(L10n.text("保留")) { model.execute(draft, .keep) }
                            .disabled(model.working[draft.id] != nil)
                        Button(L10n.text("延后一周")) {
                            let date = max(draft.deadline ?? Date(), Date()).addingTimeInterval(DraftLifecycle.temporaryInterval)
                            model.execute(draft, .postpone(until: date))
                        }.disabled(model.working[draft.id] != nil)
                    } else if draft.state == .kept {
                        Button(L10n.text("转为临时草稿")) { model.execute(draft, .makeTemporary) }
                            .disabled(model.working[draft.id] != nil)
                    }
                    Button(L10n.text("进入会议提词…")) {
                        let base = draft.revision
                        TeleprompterCoordinator.shared.openDraft(text: model.edit(of: draft).body,
                            libraryID: draft.libraryID, isCurrent: {
                                (try? model.context.store.entries(in: draft.libraryID))?
                                    .contains { $0.id == draft.id && $0.revision == base } == true
                            })
                    }
                    Spacer()
                    Button(L10n.text("移入草稿废纸篓"), role: .destructive) { model.execute(draft, .trash) }
                        .disabled(model.working[draft.id] != nil || protected.contains(where: \.preventsEditingTransition))
                }
            }
            .disabled(model.busy)
        }
    }
}
