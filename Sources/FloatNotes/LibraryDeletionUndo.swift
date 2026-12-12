import AppKit
import Combine

/// The banner groups only the successful WAL records of one user operation.
/// Conflicts remain in persistent change history; this shortcut never invents
/// inverse file writes, overwrites replacements, or touches attachments.
final class LibraryDeletionUndo: ObservableObject {
    static let shared = LibraryDeletionUndo()
    struct Item {
        let record: ReversibleOperationStore.Record
        let filename: String
        let wasPinned: Bool
    }
    struct Batch: Identifiable {
        let id: UUID
        let root: URL
        let libraryID: UUID
        var items: [Item]
    }
    private struct Pending {
        let id: UUID
        let root: URL
        let targets: Set<NoteAppearanceIdentity>
        var items: [Item] = []
    }
    @Published private(set) var batches: [Batch] = []
    @Published private(set) var isUndoing = false
    @Published private(set) var message: String?
    private var messageRoot: URL?
    private var pending: Pending?

    var latest: Batch? {
        guard let library = NoteStore.shared.appearanceLibraryID() else { return nil }
        return batches.last { $0.root == NoteStore.shared.root && $0.libraryID == library }
    }
    var currentMessage: String? { messageRoot == NoteStore.shared.root ? message : nil }

    func beginBatch(targets: Set<NoteAppearanceIdentity>, root: URL) -> UUID {
        let id = UUID()
        pending = Pending(id: id, root: root, targets: targets)
        return id
    }

    func record(_ record: ReversibleOperationStore.Record, filename: String,
                identity: NoteAppearanceIdentity?, wasPinned: Bool, batchID: UUID?) {
        let item = Item(record: record, filename: filename, wasPinned: wasPinned)
        if let batchID, pending?.id == batchID, let identity,
           pending?.root == NoteStore.shared.root, pending?.targets.contains(identity) == true {
            pending?.items.append(item)
        } else {
            let batch = Batch(id: UUID(), root: NoteStore.shared.root, libraryID: record.operation.libraryID, items: [item])
            batches.append(batch)
            showToast(batch)
        }
        message = nil
    }

    func finishBatch(_ id: UUID) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        guard let first = pending.items.first else { return }
        let batch = Batch(id: id, root: pending.root, libraryID: first.record.operation.libraryID, items: pending.items)
        batches.append(batch)
        showToast(batch)
        message = nil
    }

    func dismiss() {
        if message != nil { message = nil; return }
        if let latest { batches.removeAll { $0.id == latest.id } }
    }

    func undoLatest(completion: ((Int, Int) -> Void)? = nil) {
        undo(batchID: latest?.id, completion: completion)
    }

    private func showToast(_ batch: Batch) {
        CaptureToast.shared.show(L10n.text("已删除 \(batch.items.count) 篇") + " · " + L10n.text("撤销"), accent: .systemGreen) { [weak self] in
            self?.undo(batchID: batch.id)
        }
    }

    private func undo(batchID: UUID?, completion: ((Int, Int) -> Void)? = nil) {
        guard !isUndoing, let batch = batches.first(where: { $0.id == batchID }), pending == nil,
              batch.root == NoteStore.shared.root, batch.libraryID == NoteStore.shared.appearanceLibraryID() else { return }
        isUndoing = true
        var restored = 0
        var skipped = 0
        var pinFailure = false
        let items = Array(batch.items.reversed())
        func next(_ index: Int) {
            guard index < items.count else {
                self.batches.removeAll { $0.id == batch.id }
                self.isUndoing = false
                self.messageRoot = batch.root
                self.message = skipped > 0 ? L10n.text("已恢复 \(restored) 篇，\(skipped) 篇存在冲突，请在修改记录中恢复") : nil
                if pinFailure { self.message = L10n.text("笔记已恢复，部分目录置顶未能恢复") }
                NoteStore.shared.notifyChanged()
                completion?(restored, skipped)
                return
            }
            let item = items[index]
            let current = { NoteStore.shared.root == batch.root && NoteStore.shared.appearanceLibraryID() == batch.libraryID }
            guard current() else {
                skipped += items.count - index
                next(items.count)
                return
            }
            LibraryOperations.shared.undo(item.record.operationID, expectedLibraryID: batch.libraryID, permitted: current) { result in
                switch result {
                case .success:
                    restored += 1
                    if item.wasPinned, current(), let identity = NoteStore.shared.appearanceIdentity(for: item.filename) {
                        do { try NoteLibraryPinStore.shared.set(true, for: identity) }
                        catch { pinFailure = true }
                    }
                case .failure: skipped += 1
                }
                DispatchQueue.main.async { next(index + 1) }
            }
        }
        next(0)
    }
}
