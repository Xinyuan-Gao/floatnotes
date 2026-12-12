import Foundation

/// Selection belongs to the current filtered result, never to the lazy rendered rows.
struct NoteLibrarySelection {
    private(set) var isSelecting = false
    private(set) var ids: Set<String> = []

    mutating func begin() {
        isSelecting = true
        ids = []
    }

    mutating func cancel() {
        isSelecting = false
        ids = []
    }

    mutating func toggle(_ id: String) {
        guard isSelecting else { return }
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    func containsAll(_ visible: Set<String>) -> Bool {
        !visible.isEmpty && visible.isSubset(of: ids)
    }

    mutating func toggleAll(_ visible: Set<String>) {
        guard isSelecting else { return }
        ids = containsAll(visible) ? [] : visible
    }

    mutating func reconcile(visible: Set<String>) {
        ids.formIntersection(visible)
    }

    mutating func removeDeleted(_ deleted: Set<String>) {
        ids.subtract(deleted)
        if ids.isEmpty { cancel() }
    }
}
