import Foundation

/// Selection belongs to the current filtered result, never to the lazy rendered rows.
struct NoteLibrarySelection {
    private(set) var isSelecting = false
    private(set) var ids: Set<String> = []
    private struct Drag {
        let order: [String]
        let anchor: Int
        let snapshot: Set<String>
        let selects: Bool
    }
    private var drag: Drag?
    var isDragging: Bool { drag != nil }

    mutating func beginDrag(at id: String, orderedIDs: [String]) {
        guard isSelecting, let anchor = orderedIDs.firstIndex(of: id) else { return }
        drag = Drag(order: orderedIDs, anchor: anchor, snapshot: ids, selects: !ids.contains(id))
        updateDrag(through: id)
    }

    mutating func updateDrag(through id: String) {
        guard isSelecting, let drag, let end = drag.order.firstIndex(of: id) else { return }
        let range = Set(drag.order[min(drag.anchor, end)...max(drag.anchor, end)])
        ids = drag.selects ? drag.snapshot.union(range) : drag.snapshot.subtracting(range)
    }

    mutating func finishDrag() { drag = nil }

    mutating func begin() {
        finishDrag()
        isSelecting = true
        ids = []
    }

    mutating func cancel() {
        finishDrag()
        isSelecting = false
        ids = []
    }

    mutating func toggle(_ id: String) {
        finishDrag()
        guard isSelecting else { return }
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    func containsAll(_ visible: Set<String>) -> Bool {
        !visible.isEmpty && visible.isSubset(of: ids)
    }

    mutating func toggleAll(_ visible: Set<String>) {
        finishDrag()
        guard isSelecting else { return }
        ids = containsAll(visible) ? [] : visible
    }

    mutating func reconcile(visible: Set<String>) {
        finishDrag()
        ids.formIntersection(visible)
    }

    mutating func removeDeleted(_ deleted: Set<String>) {
        finishDrag()
        ids.subtract(deleted)
        if ids.isEmpty { cancel() }
    }
}
