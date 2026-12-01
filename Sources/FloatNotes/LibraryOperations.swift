import AppKit

/// The write boundary shared by AI actions, the inbox, and later capture features.
/// Work is planned against a concrete library and then committed on the note manager's main-thread gate.
final class LibraryOperations {
    static let shared = LibraryOperations()

    private let directory = ReversibleOperationStore.privateDirectory()
    lazy var drafts = DraftLifecycleStore(directory: directory)
    lazy var recovery = NoteRecoveryStore(directory: directory)
    private var current: ReversibleOperationStore?
    private var visitedLibraries: [UUID: ReversibleOperationStore] = [:]
    private var currentRoot: URL?
    private var currentLibraryID: UUID?
    private var recoveryFailure: Error?
    private var didRecoverLegacy = false
    private var needsRecovery = true
    private var lifecycleTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    enum Failure: LocalizedError {
        case libraryChanged
        case noHistory
        case versionChanged(String)
        case editorHasUnpostedChanges(String)
        case recovering
        case invalidContent
        var errorDescription: String? {
            switch self {
            case .libraryChanged: return L10n.text("笔记库已切换，请在原笔记库重新执行。")
            case .noHistory: return L10n.text("当前笔记库没有可撤销的 AI 修改。")
            case .versionChanged(let id): return L10n.text("「\(id)」的文件版本已变化，请重新核对。")
            case .editorHasUnpostedChanges(let id): return L10n.text("「\(id)」还有未保存的内容，请在保存后重新投放。")
            case .recovering: return L10n.text("有一笔未完成的操作需要先恢复。请查看修改记录及其恢复副本。")
            case .invalidContent: return L10n.text("所选 Markdown 无法安全读取。")
            }
        }
    }

    /// GC calls this before enumerating references. Any unreadable journal blocks collection.
    func ready(expectedLibraryID: UUID? = nil, in notes: NoteStore = .shared) throws -> ReversibleOperationStore {
        guard let library = notes.appearanceLibraryID(create: true),
              expectedLibraryID == nil || expectedLibraryID == library else { throw Failure.libraryChanged }
        let root = notes.root
        if current == nil || currentRoot != root || currentLibraryID != library {
            currentRoot = root
            currentLibraryID = library
            didRecoverLegacy = false
            needsRecovery = true
            current = ReversibleOperationStore(libraryID: library, root: root, privateDirectory: directory,
                                                preserveNoteIdentity: notes.publishWithAppearance,
                                                noteIdentity: { [weak notes] id in
                                                    guard notes?.root == root else { return nil }
                                                    return notes?.appearanceIdentity(for: id)?.noteID
                                                }, reconcilePublishedNote: notes.reconcilePublishedNote,
                                                attachmentReferencesInMarkdown: { DraftAttachmentReferences.inMarkdown($0) })
        }
        guard let current else { throw Failure.libraryChanged }
        visitedLibraries[library] = current
        do {
            if needsRecovery {
                try current.recover()
                needsRecovery = false
            }
            if !didRecoverLegacy {
                didRecoverLegacy = true
                do { try DailyNoteTriage.recoverLegacyArchive() }
                catch { didRecoverLegacy = false; throw error }
            }
            recoveryFailure = nil
        } catch {
            recoveryFailure = error
            throw error
        }
        return current
    }

    func checkWritableNote(_ id: String, in notes: NoteStore) throws {
        try ready(in: notes).recover()
    }

    @MainActor func activate() {
        do {
            _ = try ready()
            scanDrafts()
        } catch {
            CaptureToast.shared.show(L10n.text("笔记库有待恢复的操作，可在修改记录中查看"), accent: .systemOrange)
        }
    }

    @MainActor func startLifecycle() {
        activate()
        guard lifecycleTimer == nil else { return }
        lifecycleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null) >= 30,
                      !NoteWindowManager.shared.isTrackingWindowGeometry else { return }
                LibraryOperations.shared.scanDrafts()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LibraryOperations.shared.scanDrafts() }
        }
    }

    @discardableResult
    func commit(_ operation: ReversibleOperation) throws -> ReversibleOperationStore.Record {
        let notes = NoteStore.shared
        let store = try ready(expectedLibraryID: operation.libraryID, in: notes)
        let record: ReversibleOperationStore.Record
        do { record = try store.commit(operation) }
        catch { needsRecovery = true; throw error }
        let ids = noteIDs(in: record.affectedTargets)
        if !ids.isEmpty { notes.invalidateAfterOperation(ids) }
        return record
    }

    func appendAI(to id: String, markdown: String, library: UUID, title: String, onSave: (() -> Void)? = nil) {
        commitWithEditors(Set([id]), library: library, make: {
            let before = try NoteStore.shared.aiSnapshot(id)
            var text = try Self.markdown(before)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = "# \(id)\n" }
            if !text.hasSuffix("\n") { text += "\n" }
            let addition = NoteStore.toDiskForm(markdown)
            let after = text + "\n" + addition
            guard Self.confirmWrite(title: title, before: nil, after: Data(addition.utf8)) else { throw CocoaError(.userCancelled) }
            return ReversibleOperation(libraryID: library, kind: .insertAI, title: title,
                changes: [.init(target: .note(id), before: before.data, after: Data(after.utf8),
                                expectedVersion: before.version)],
                attachmentReferences: DraftAttachmentReferences.inMarkdown(text + "\n" + addition))
        }, completion: { result in
            if case .success = result { onSave?() }
            self.presentResult(result)
        })
    }

    func commitWithEditors(_ ids: Set<String>, library: UUID, requireCleanEditors: Bool = false,
                           make: @escaping () throws -> ReversibleOperation,
                           completion: @escaping (Result<ReversibleOperationStore.Record, Error>) -> Void) {
        guard NoteStore.shared.appearanceLibraryID() == library else {
            completion(.failure(Failure.libraryChanged))
            return
        }
        NoteWindowManager.shared.withSavedNotesForTriage(ids, requireCleanEditors: requireCleanEditors, change: {
            let outcome = Result {
                guard NoteStore.shared.appearanceLibraryID() == library else { throw Failure.libraryChanged }
                return try self.commit(make())
            }
            let changed = (try? outcome.get()).map { self.noteIDs(in: $0.affectedTargets) } ?? []
            return (outcome, changed)
        }) { completion($0.flatMap { $0 }) }
    }

    func presentResult(_ result: Result<ReversibleOperationStore.Record, Error>) {
        switch result {
        case .success(let record): showCommitted(record)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
        }
    }

    static func confirmWrite(title: String, before: Data?, after: Data?) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = L10n.text("确认后提交本地修改。提交后可从修改记录中撤销。")
        alert.accessoryView = diffView(original: before, current: before, proposed: after)
        alert.addButton(withTitle: L10n.text("确认写入"))
        alert.addButton(withTitle: L10n.text("取消"))
        return alert.runMeetingSensitiveModal() == .alertFirstButtonReturn
    }

    func showCommitted(_ record: ReversibleOperationStore.Record, message: String? = nil) {
        let id = record.operationID
        let library = record.operation.libraryID
        CaptureToast.shared.show(message ?? L10n.text("已保存 · 点击撤销"), accent: .systemGreen) { [weak self] in
            self?.undo(id, expectedLibraryID: library)
        }
    }

    func undoLastAI() {
        do {
            let history = try accessibleHistory()
            guard let record = history.first(where: { $0.isAI && $0.status == .committed }) else {
                throw Failure.noHistory
            }
            undo(record.operationID, expectedLibraryID: record.operation.libraryID)
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    func undo(_ id: UUID, expectedLibraryID: UUID, permitted: @escaping () -> Bool = { true },
              completion: ((Result<ReversibleOperationStore.Record, Error>) -> Void)? = nil) {
        guard permitted() else {
            completion?(.failure(CocoaError(.userCancelled)))
            return
        }
        let notes = NoteStore.shared
        guard notes.appearanceLibraryID() == expectedLibraryID else {
            if let completion {
                completion(.failure(Failure.libraryChanged))
                return
            }
            if let old = visitedLibraries[expectedLibraryID] {
                showUndoConflict(old, id: id, message: Failure.libraryChanged.localizedDescription)
            } else { CaptureToast.shared.show(Failure.libraryChanged.localizedDescription, accent: .systemOrange) }
            return
        }
        do {
            let store = try ready(expectedLibraryID: expectedLibraryID)
            let record = try store.history().first(where: { $0.operationID == id })
            guard let record else { throw Failure.noHistory }
            let ids = noteIDs(in: record.affectedTargets)
            NoteWindowManager.shared.withSavedNotesForTriage(ids, change: {
                let outcome = Result {
                    guard permitted() else { throw CocoaError(.userCancelled) }
                    guard notes.appearanceLibraryID() == expectedLibraryID else { throw Failure.libraryChanged }
                    let current = try store.undo(id)
                    notes.invalidateAfterOperation(ids)
                    return current
                }
                return (outcome, (try? outcome.get()) == nil ? [] : ids)
            }) { result in
                let outcome = result.flatMap { $0 }
                if let completion {
                    completion(outcome)
                    return
                }
                switch outcome {
                case .success:
                    CaptureToast.shared.show(L10n.text("已撤销 · \(record.title)"), accent: .systemGreen)
                case .failure(let error):
                    self.showUndoConflict(store, id: id, message: error.localizedDescription)
                }
            }
        } catch {
            if let completion {
                completion(.failure(error))
                return
            }
            if let current, currentLibraryID == expectedLibraryID {
                showUndoConflict(current, id: id, message: error.localizedDescription)
            } else { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
        }
    }

    private func accessibleHistory(target: String? = nil) throws -> [ReversibleOperationStore.Record] {
        _ = try? ready()
        guard let current else { throw Failure.libraryChanged }
        return try current.history(target: target.map { .note($0) }).sorted { $0.createdAt > $1.createdAt }
    }

    func showHistory(target: String? = nil) {
        do {
            let records = try accessibleHistory(target: target)
            guard !records.isEmpty else {
                CaptureToast.shared.show(L10n.text("此处尚无可显示的修改记录"), accent: .systemGray)
                return
            }
            let alert = NSAlert()
            alert.messageText = target.map { L10n.text("「\($0)」的修改记录") } ?? L10n.text("最近修改记录")
            if let recoveryFailure { alert.informativeText = recoveryFailure.localizedDescription }
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 440, height: 30))
            let shown = Array(records.prefix(40))
            picker.addItems(withTitles: shown.map { record in
                let date = record.createdAt.formatted(date: .abbreviated, time: .shortened)
                return "\(date) · \(record.title) · \(Self.statusLabel(record.status))"
            })
            alert.accessoryView = picker
            alert.addButton(withTitle: L10n.text("撤销或查看恢复"))
            alert.addButton(withTitle: L10n.text("关闭"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runMeetingSensitiveModal() == .alertFirstButtonReturn, shown.indices.contains(picker.indexOfSelectedItem) {
                let record = shown[picker.indexOfSelectedItem]
                if record.status == .prepared || record.status == .undoPrepared {
                    if let current { showUndoConflict(current, id: record.operationID, message: Failure.recovering.localizedDescription) }
                } else { undo(record.operationID, expectedLibraryID: record.operation.libraryID) }
            }
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    func clearHistoryWithConfirmation() {
        let library = NoteStore.shared.appearanceLibraryID()
        guard let library else { return }
        let first = NSAlert()
        first.messageText = L10n.text("清空当前库的历史？")
        first.informativeText = L10n.text("历史的恢复数据与附件保护将被移除。当前 Markdown 保留。")
        first.addButton(withTitle: L10n.text("继续"))
        first.addButton(withTitle: L10n.text("取消"))
        guard first.runMeetingSensitiveModal() == .alertFirstButtonReturn else { return }
        let second = NSAlert()
        second.messageText = L10n.text("确认永久清空修改历史")
        second.addButton(withTitle: L10n.text("清空历史"))
        second.addButton(withTitle: L10n.text("取消"))
        guard second.runMeetingSensitiveModal() == .alertFirstButtonReturn else { return }
        do {
            let store = try ready(expectedLibraryID: library)
            try store.clearCommittedHistory()
            CaptureToast.shared.show(L10n.text("已清空当前库的修改历史"), accent: .systemGreen)
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    /// Preserve Finder's existing restore workflow without using it as the WAL.
    func offerFinderTrashCopy(_ bytes: Data, filename: String) {
        let scratch = directory.appendingPathComponent("finder-trash-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let file = scratch.appendingPathComponent(filename)
            try ReversibleOperationStore.publish(data: bytes, to: file, expecting: .init(data: nil, version: nil))
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        } catch { NSLog("[reversible] Finder trash copy unavailable (%ld)", (error as NSError).code) }
    }

    func showSaveConflicts() {
        do {
            guard let library = NoteStore.shared.appearanceLibraryID() else { throw Failure.libraryChanged }
            let records = try recovery.list(library: library)
            guard !records.isEmpty else {
                CaptureToast.shared.show(L10n.text("当前笔记库没有待处理的保存冲突"), accent: .systemGray)
                return
            }
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 28))
            picker.addItems(withTitles: records.map { "\($0.noteID) · \($0.updatedAt.formatted())" })
            let alert = NSAlert()
            alert.messageText = L10n.text("处理保存冲突")
            alert.accessoryView = picker
            alert.addButton(withTitle: L10n.text("查看差异"))
            alert.addButton(withTitle: L10n.text("取消"))
            if alert.runMeetingSensitiveModal() == .alertFirstButtonReturn, records.indices.contains(picker.indexOfSelectedItem) {
                showSaveConflict(records[picker.indexOfSelectedItem])
            }
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    func showSaveConflict(_ offered: NoteWriteConflict) {
        let recent = (try? recovery.list(library: offered.libraryID))?.first { $0.id == offered.id }
        let value = recent ?? offered
        let alert = NSAlert()
        alert.messageText = L10n.text("「\(value.noteID)」检测到同期修改")
        alert.informativeText = L10n.text("本地编辑和外部文件都已保留。恢复副本后可继续使用磁盘上的笔记。")
        alert.accessoryView = Self.diffView(original: value.before, current: value.external, proposed: value.local)
        alert.addButton(withTitle: L10n.text("恢复为副本…"))
        alert.addButton(withTitle: L10n.text("稍后"))
        guard alert.runMeetingSensitiveModal() == .alertFirstButtonReturn,
              let destination = Self.copyDestination(value.noteID + "（恢复副本）.md") else { return }
        do {
            try recovery.export(value, to: destination)
            try recovery.remove(value)
            let notes = NoteStore.shared
            notes.resolveConflict(value)
            if notes.appearanceLibraryID() == value.libraryID, !notes.hasPendingWrite(value.noteID) {
                if let editor = NoteWindowManager.shared.editor(for: value.noteID) {
                    editor.load(markdown: NoteStore.toEditorForm(notes.loadForEditor(value.noteID)))
                }
            }
            CaptureToast.shared.show(L10n.text("恢复副本已保存"), accent: .systemGreen)
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    private func showUndoConflict(_ store: ReversibleOperationStore, id: UUID, message: String) {
        do {
            let copies = try store.recoveryCopies(for: id).filter { copy in
                if case .note = copy.target { return true }
                return false
            }
            guard !copies.isEmpty else { throw Failure.recovering }
            let alert = NSAlert()
            alert.messageText = L10n.text("修改冲突 · 选择恢复对象")
            alert.informativeText = message
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 440, height: 28))
            picker.addItems(withTitles: copies.map(\.suggestedName))
            alert.accessoryView = picker
            let record = try store.history().first { $0.operationID == id }
            let pending = record?.status == .prepared || record?.status == .undoPrepared
            alert.addButton(withTitle: L10n.text("查看差异"))
            alert.addButton(withTitle: L10n.text("取消"))
            if pending { alert.addButton(withTitle: L10n.text("保留当前文件并结束恢复…")) }
            let action = alert.runMeetingSensitiveModal()
            if pending, action == .alertThirdButtonReturn {
                let confirm = NSAlert()
                confirm.messageText = L10n.text("保留当前文件并结束恢复")
                confirm.informativeText = L10n.text("本次操作可能已部分应用。继续会保留所有当前文件和可导出的恢复数据，无需覆盖现有内容。")
                confirm.addButton(withTitle: L10n.text("确认结束恢复"))
                confirm.addButton(withTitle: L10n.text("取消"))
                guard confirm.runMeetingSensitiveModal() == .alertFirstButtonReturn,
                      NoteStore.shared.appearanceLibraryID() == store.libraryID else { return }
                _ = try store.keepCurrentAfterConflict(id)
                needsRecovery = true
                _ = try ready(expectedLibraryID: store.libraryID)
                CaptureToast.shared.show(L10n.text("当前文件已保留，恢复记录仍可查看"), accent: .systemGreen)
                return
            }
            guard action == .alertFirstButtonReturn, copies.indices.contains(picker.indexOfSelectedItem) else { return }
            let copy = copies[picker.indexOfSelectedItem]
            let recoveryBytes = record?.status == .prepared ? copy.proposed : copy.original
            let detail = NSAlert()
            detail.messageText = copy.suggestedName
            detail.accessoryView = Self.diffView(original: copy.original, current: copy.current, proposed: recoveryBytes)
            if recoveryBytes != nil { detail.addButton(withTitle: L10n.text("恢复为副本…")) }
            detail.addButton(withTitle: L10n.text("关闭"))
            guard detail.runMeetingSensitiveModal() == .alertFirstButtonReturn, let bytes = recoveryBytes,
                  let path = Self.copyDestination(copy.suggestedName) else { return }
            try ReversibleOperationStore.publish(data: bytes, to: path, expecting: .init(data: nil, version: nil))
            CaptureToast.shared.show(L10n.text("恢复副本已保存"), accent: .systemGreen)
        } catch { CaptureToast.shared.show(message, accent: .systemOrange) }
    }

    static func markdown(_ snapshot: ReversibleOperation.Snapshot) throws -> String {
        guard let data = snapshot.data else { return "" }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalidContent }
        return text
    }

    private func noteIDs(in targets: [ReversibleOperation.Target]) -> Set<String> {
        Set(targets.compactMap { if case .note(let id) = $0 { return id }; return nil })
    }

    private static func statusLabel(_ state: ReversibleOperationStore.Status) -> String {
        switch state {
        case .prepared, .undoPrepared: return L10n.text("待恢复")
        case .committed: return L10n.text("已提交")
        case .undone: return L10n.text("已撤销")
        case .rolledBack: return L10n.text("已回滚")
        case .resolved: return L10n.text("已保留当前文件")
        }
    }

    private static func copyDestination(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = NoteStore.shared.root
        return panel.runMeetingSensitiveModal() == .OK ? panel.url : nil
    }

    private static func diffView(original: Data?, current: Data?, proposed: Data?) -> NSScrollView {
        func text(_ data: Data?) -> String { data.map { String(decoding: $0, as: UTF8.self) } ?? L10n.text("（文件不存在）") }
        let view = NSTextView()
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.string = L10n.text("── 应用编辑前 ──\n\(text(original))\n\n── 磁盘当前内容 ──\n\(text(current))\n\n── 恢复副本内容 ──\n\(text(proposed))")
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 530, height: 260))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = view
        view.frame = scroll.contentView.bounds
        return scroll
    }
}

extension LibraryOperations {
    @MainActor
    func showDraftInbox() {
        do {
            let store = try ready()
            let library = store.libraryID
            DraftInboxWindow.shared.show(DraftInboxContext(libraryID: library, store: drafts,
                topics: {
                    guard NoteStore.shared.appearanceLibraryID() == library else { return [] }
                    return NoteStore.shared.allNoteIDs()
                }, attachmentURL: { name in
                    guard NoteStore.shared.appearanceLibraryID() == library,
                          DraftAttachmentReferences.validFilename(name) else { return nil }
                    return NoteStore.shared.attachmentsDir.appendingPathComponent(name)
                }, protections: { [weak self] record in
                    guard let self else { return [.inFlightOperation] }
                    return (try? self.protection(for: record)) ?? [.inFlightOperation]
                }, create: { [weak self] draft in
                    guard let self else { throw Failure.recovering }
                    _ = try self.createDraft(draft)
                }, mutate: { [weak self] draft, command in
                    guard let self else { throw Failure.recovering }
                    try self.mutateDraft(draft, command: command)
                }, archive: { [weak self] draft, edit, choice, _, completion in
                    guard let self else { completion(.failure(Failure.recovering)); return }
                    self.archiveDraft(draft, edit: edit, choice: choice, completion: completion)
                }, autoTrash: { Self.autoTrash(library) }, setAutoTrash: { enabled in
                    guard NoteStore.shared.appearanceLibraryID() == library else { return }
                    UserDefaults.standard.set(enabled, forKey: Self.autoTrashKey(library))
                    self.scanDrafts()
                }))
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    @MainActor
    @discardableResult
    func createDraft(_ draft: DraftRecord, newAttachments: [ReversibleOperation.Change] = []) throws
        -> ReversibleOperationStore.Record {
        let store = try ready(expectedLibraryID: draft.libraryID)
        let change = try drafts.prepareCreate(draft)
        for filename in draft.requiredAttachmentNames where !newAttachments.contains(where: { $0.target == .attachment(filename) }) {
            guard try store.snapshot(.attachment(filename)).data != nil else { throw CocoaError(.fileReadNoSuchFile) }
        }
        let saved = try commit(.init(libraryID: draft.libraryID, kind: draft.isAIGenerated ? .createDraft : .draftState,
            title: "新建草稿 · " + draft.title, changes: newAttachments + [try changeWithVersion(change, store: store)],
            attachmentReferences: draft.referencedAttachments))
        DraftInboxWindow.shared.refresh(libraryID: draft.libraryID)
        return saved
    }

    @MainActor
    @discardableResult
    func savePinnedDraft(title: String, markdown: String = "", image: Data? = nil) -> Bool {
        do {
            let store = try ready()
            let library = store.libraryID
            let filename = UUID().uuidString + ".png"
            let draft = DraftRecord(libraryID: library, title: title, body: markdown,
                assets: image == nil ? [] : [DraftAsset(filename: filename, figureNumber: 1)])
            let attachment: [ReversibleOperation.Change] = image.map {
                [.init(target: .attachment(filename), before: nil, after: $0)]
            } ?? []
            let shown = try DraftHandoff.markdown(draft)
            guard Self.confirmWrite(title: L10n.text("新建草稿 · \(draft.title)"), before: nil, after: Data(shown.utf8)) else { return false }
            let record = try createDraft(draft, newAttachments: attachment)
            showCommitted(record)
            return true
        } catch {
            CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange)
            return false
        }
    }

    @MainActor
    func saveAIAsDraft(title: String, markdown: String, library: UUID) {
        let draft = DraftRecord(libraryID: library, title: title, body: markdown, isAIGenerated: true)
        do {
            guard NoteStore.shared.appearanceLibraryID() == library else { throw Failure.libraryChanged }
            let shown = try DraftHandoff.markdown(draft)
            guard Self.confirmWrite(title: L10n.text("新建 AI 草稿 · \(draft.title)"), before: nil, after: Data(shown.utf8)) else { return }
            let record = try createDraft(draft)
            AIPopupPanel.markCurrentOutputSaved(markdown)
            showCommitted(record)
        } catch { CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange) }
    }

    @MainActor
    private func mutateDraft(_ draft: DraftRecord, command: DraftCommand) throws {
        let store = try ready(expectedLibraryID: draft.libraryID)
        var protected = try protection(for: draft)
        if case .trash = command { protected.remove(.activeEditor) }
        guard let mutation = try drafts.prepare(id: draft.id, libraryID: draft.libraryID,
                expectedRevision: draft.revision, command: command, protection: protected) else { return }
        let change = try changeWithVersion(mutation, store: store)
        if case .purge = command {
            let before = try store.snapshot(change.target)
            guard before.data == mutation.before else { throw DraftLifecycleError.conflict }
            try ReversibleOperationStore.publish(data: nil, to: mutation.url, expecting: before)
        } else {
            let kind: ReversibleOperation.Kind
            switch command {
            case .trash: kind = .trash
            case .restore: kind = .restoreDraft
            default: kind = .draftState
            }
            let record = try commit(.init(libraryID: draft.libraryID, kind: kind, title: "草稿状态 · " + draft.title,
                changes: [change],
                attachmentReferences: draft.referencedAttachments.union(mutation.afterRecord?.referencedAttachments ?? [])))
            if kind == .trash { showCommitted(record) }
        }
        DraftInboxWindow.shared.refresh(libraryID: draft.libraryID)
    }

    @MainActor
    private func archiveDraft(_ draft: DraftRecord, edit: DraftEdit, choice: DraftArchiveChoice,
                              completion: @escaping (Result<String, Error>) -> Void) {
        do {
            let notes = NoteStore.shared
            let target = try notes.validatedRenameID(choice.title)
            let library = draft.libraryID
            let operationID = UUID()
            commitWithEditors([target], library: library, make: {
                let store = try self.ready(expectedLibraryID: library)
                let origin = try store.snapshot(.note(target))
                switch choice {
                case .append: guard origin.data != nil else { throw NoteStore.FileChangeError.missing(target) }
                case .create: guard origin.data == nil else { throw NoteStore.FileChangeError.exists(target) }
                }
                let protections = try self.protection(for: draft)
                guard !protections.contains(.sendingSnapshot), !protections.contains(.inFlightOperation) else {
                    throw DraftLifecycleError.protected
                }
                guard let draftChange = try self.drafts.prepare(id: draft.id, libraryID: library,
                      expectedRevision: draft.revision, command: .archive(.init(noteID: target, operationID: operationID), edit: edit),
                      protection: protections),
                      let archived = draftChange.afterRecord else { throw DraftLifecycleError.conflict }
                let chunk = try DraftHandoff.markdown(archived)
                let referenced = DraftAttachmentReferences.inMarkdown(chunk)
                for name in DraftAttachmentReferences.inMarkdown(chunk, conservative: false) {
                    guard try store.snapshot(.attachment(name)).data != nil else { throw CocoaError(.fileReadNoSuchFile) }
                }
                var content = try Self.markdown(origin)
                if content.isEmpty { content = "# \(target)\n" }
                if !content.hasSuffix("\n") { content += "\n" }
                let result = content + "\n" + chunk
                guard Self.confirmWrite(title: L10n.text("归档到「\(target)」并从待整理移出"), before: origin.data,
                                        after: Data(result.utf8)) else { throw CocoaError(.userCancelled) }
                let afterConfirm = try self.ready(expectedLibraryID: library)
                return .init(operationID: operationID, libraryID: library,
                    kind: draft.isAIGenerated ? .archiveAI : .archive,
                    title: "归档草稿 · " + edit.title + " → " + target,
                    changes: [.init(target: .note(target), before: origin.data, after: Data(result.utf8),
                                    expectedVersion: origin.version),
                              try self.changeWithVersion(draftChange, store: afterConfirm)],
                    attachmentReferences: draft.referencedAttachments.union(archived.referencedAttachments).union(referenced))
            }, completion: { result in
                if let record = try? result.get() {
                    self.showCommitted(record)
                    DraftInboxWindow.shared.refresh(libraryID: library)
                }
                completion(result.map { _ in target })
            })
        } catch { completion(.failure(error)) }
    }

    @MainActor
    private func scanDrafts() {
        guard !NoteWindowManager.shared.isChangingNotesDirectory, !NoteWindowManager.shared.isTrackingWindowGeometry else { return }
        do {
            let store = try ready()
            let library = store.libraryID
            let plan = try drafts.planScan(libraryID: library, autoTrash: Self.autoTrash(library), protection: protection(for:))
            var updates = [ReversibleOperation.Change]()
            var refs: Set<String> = []
            for mutation in plan.mutations {
                updates.append(try changeWithVersion(mutation, store: store))
                refs.formUnion(mutation.beforeRecord?.referencedAttachments ?? [])
            }
            if !updates.isEmpty {
                try commit(.init(libraryID: library, kind: .draftState, title: "草稿到期扫描",
                                 changes: updates, attachmentReferences: refs))
                DraftInboxWindow.shared.refresh(libraryID: library)
            }
        } catch { NSLog("[drafts] scan paused (%ld)", (error as NSError).code) }
    }

    @MainActor
    private func protection(for draft: DraftRecord) throws -> Set<DraftProtectionReason> {
        let store = try ready(expectedLibraryID: draft.libraryID)
        let notes = NoteStore.shared
        let markdown = try AttachmentGC.markdownProtection(in: notes)
        let subject = draft.referencedAttachments
        var flags: Set<DraftProtectionReason> = []
        if DraftInboxWindow.shared.activelyEditing(libraryID: draft.libraryID, id: draft.id)
            || !markdown.uncommitted.isDisjoint(with: subject) { flags.insert(.activeEditor) }
        if !markdown.persisted.isDisjoint(with: subject) { flags.insert(.formalNote) }
        if !(try recovery.protectedReferences(library: draft.libraryID)).isDisjoint(with: subject) { flags.insert(.recovery) }
        if !(try drafts.protectedReferences(libraryID: draft.libraryID, excluding: draft.id)).isDisjoint(with: subject) {
            flags.insert(.otherDraft)
        }
        let sending = Set((AIPopupPanel.protectedAttachmentMarkdown + TriageWindowController.shared.protectedAttachmentMarkdown)
            .flatMap { DraftAttachmentReferences.inMarkdown($0) })
        if !sending.isDisjoint(with: subject) { flags.insert(.sendingSnapshot) }
        let target = ReversibleOperation.Target.state(drafts.url(libraryID: draft.libraryID, id: draft.id).lastPathComponent)
        for record in try store.history() {
            let touchesDraft = record.affectedTargets.contains(target)
            let touchesAssets = !record.operation.attachmentReferences.isDisjoint(with: subject)
            guard touchesDraft || touchesAssets else { continue }
            if record.status == .prepared || record.status == .undoPrepared { flags.insert(.inFlightOperation) }
            if record.status == .committed || draft.state == .trash {
                // An automatic bookkeeping transition doesn't keep its own draft in
                // Pending forever. The reversible snapshots still protect a purge.
                if record.operation.kind != .draftState || draft.state == .trash || !touchesDraft {
                    flags.insert(.undoHistory)
                }
            }
        }
        return flags
    }

    private func changeWithVersion(_ mutation: DraftMutation, store: ReversibleOperationStore) throws
        -> ReversibleOperation.Change {
        let target = ReversibleOperation.Target.state(mutation.filename)
        let snapshot = try store.snapshot(target)
        guard mutation.before == snapshot.data else { throw DraftLifecycleError.conflict }
        return .init(target: target, before: mutation.before, after: mutation.after, expectedVersion: snapshot.version)
    }

    private static func autoTrashKey(_ library: UUID) -> String { "draftAutoTrash." + library.uuidString }
    private static func autoTrash(_ library: UUID) -> Bool {
        UserDefaults.standard.bool(forKey: autoTrashKey(library))
    }
}
