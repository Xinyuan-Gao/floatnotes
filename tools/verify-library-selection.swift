import Foundation

@main
struct LibrarySelectionCheck {
    static func main() {
        var selection = NoteLibrarySelection()
        let all = Set((0..<120).map { "Fixture-\($0)" })
        selection.toggle("Fixture-0")
        precondition(selection.ids.isEmpty && !selection.isSelecting)
        selection.begin()
        precondition(selection.isSelecting && selection.ids.isEmpty)
        selection.toggle("Fixture-0")
        precondition(selection.ids == ["Fixture-0"])
        selection.toggle("Fixture-0")
        precondition(selection.ids.isEmpty)
        selection.toggleAll(all)
        precondition(selection.ids == all && selection.containsAll(all))
        // This list is much larger than the viewport; selection uses the full filtered result.
        let filtered: Set<String> = ["Fixture-3", "Fixture-109"]
        selection.reconcile(visible: filtered)
        precondition(selection.ids == filtered)
        selection.reconcile(visible: all)
        precondition(selection.ids == filtered, "Clearing search must not resurrect hidden selections")
        selection.toggleAll(all)
        precondition(selection.ids == all)
        selection.toggleAll(all)
        precondition(selection.ids.isEmpty && !selection.containsAll([]))
        selection.toggleAll(filtered)
        selection.removeDeleted(["Fixture-3"])
        precondition(selection.isSelecting && selection.ids == ["Fixture-109"], "Failed deletions stay selected")
        selection.removeDeleted(["Fixture-109"])
        precondition(!selection.isSelecting && selection.ids.isEmpty)
        selection.begin()
        selection.toggleAll(all)
        selection.cancel()
        selection.begin()
        precondition(selection.ids.isEmpty)
        selection.toggleAll(all)
        selection.reconcile(visible: [])
        precondition(selection.ids.isEmpty)
        print("PASS library selection: 120 results, toggle, filtered select all, hidden selection removal, cancel and partial failure")
    }
}
