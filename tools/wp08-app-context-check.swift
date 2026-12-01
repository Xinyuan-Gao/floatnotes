import Foundation

@main
struct WP08AppContextCheck {
    private static let own = "com.xy.floatnotes.wp08.context-check"
    private static let figma = "com.figma.desktop"
    private static let chrome = "com.google.chrome"
    private static let finder = "com.apple.finder"
    private static let library = UUID()

    static func main() throws {
        try contextTransitions()
        try currentOrderOnly()
        try hiddenRankingPersistence()
        try sampledSimulatedActivation()
    }

    private static func contextTransitions() throws {
        var context = EdgeAppContext(ownBundleID: own.uppercased())
        let global = item(0, [])
        let figmaOnly = item(1, [figma])
        let multiple = item(2, [figma, chrome])

        try expect(!context.activate(own), "own activation at launch must not establish an external context")
        try expect(context.frontApp == own && context.previousFrontApp == nil && context.activeContextBundleID == nil,
                   "own activation with no previously observed app remains unresolved")
        try expect(context.admits(global) && !context.admits(figmaOnly), "global is visible before the first external context")

        try expect(context.activate("  COM.FIGMA.Desktop\n"), "case and whitespace normalized before matching")
        try expect(context.frontApp == figma && context.previousFrontApp == figma && context.activeContextBundleID == figma,
                   "external activation establishes the working app")
        try expect(context.admits(global) && context.admits(figmaOnly) && context.admits(multiple),
                   "global, one-app and multi-app bindings all match")
        try expect(!context.activate(own), "own activation does not request a different visibility context")
        try expect(context.frontApp == own && context.previousFrontApp == figma && context.activeContextBundleID == figma,
                   "thumbnails remain visible while a FloatNotes menu or editor is focused")
        try expect(!context.activate(figma), "returning to the same external app does not change visibility")
        try expect(context.activate(chrome) && context.admits(multiple) && !context.admits(figmaOnly),
                   "multi-app binding matches either app and single-app binding retracts")
        try expect(context.activate(finder) && context.admits(global) && !context.admits(multiple),
                   "unrelated app sees only global tabs")
        try expect(context.activate(figma) && context.admits(figmaOnly), "returning restores the single-app tab")
        try expect(context.activate(nil) && context.activeContextBundleID == nil && !context.admits(figmaOnly) && context.admits(global),
                   "unknown application never guesses a binding match")
        print("PASS context startup, normalization, self no-flash, multi-match, restore and unknown app")
    }

    private static func currentOrderOnly() throws {
        var context = EdgeAppContext(ownBundleID: own)
        _ = context.activate(figma)
        let first = item(0, [])
        let hiddenA = item(3, [chrome])
        let moved = item(5, [figma])
        let hiddenB = item(8, [finder])
        let last = item(9, [figma, chrome])
        let otherSide = item(5, [], edge: .left)
        let otherDisplay = item(5, [], display: "external")
        let original = [last, hiddenB, otherSide, moved, hiddenA, first, otherDisplay]

        let changed = context.moved(last.tabID, by: -2, among: original)
        try expect(Set(changed.map(\.tabID)) == Set([last.tabID, first.tabID, moved.tabID]),
                   "reorder emits only changed admitted rows of the same placement group")
        let updated = replacing(changed, in: original)
        try expect(ordered(updated.filter { $0.preferredEdge == .right && $0.displayKey == "main" }).map(\.tabID) ==
                   [last.tabID, hiddenA.tabID, first.tabID, hiddenB.tabID, moved.tabID],
                   "ordinary unique visible slots are reused while hidden slots remain in place")
        try expect(replacing(changed, in: original).filter { [$0.tabID] == [hiddenA.tabID] } == [hiddenA],
                   "hidden row content and rank are byte-stable values")
        try expect(context.moved(hiddenA.tabID, by: -1, among: original).isEmpty &&
                   context.moved(first.tabID, by: -1, among: original).isEmpty,
                   "hidden and already-first targets do not reorder")

        let tieA = item(2, [])
        let tieB = item(2, [figma])
        let tieHidden = item(2, [chrome])
        let ties = ordered([tieA, tieB])
        let tieResult = replacing(context.moved(ties[1].tabID, by: -1, among: [tieA, tieHidden, tieB]),
                                  in: [tieA, tieHidden, tieB])
        try expect(ordered(tieResult.filter { context.admits($0) }).map(\.tabID) == [ties[1].tabID, ties[0].tabID] &&
                   tieResult.contains(tieHidden), "legacy duplicate rank indices still allow a visible move without modifying a hidden tie")
        print("PASS visible-only ranking, reused slots, other displays and sides, and legacy tied rows")
    }

    private static func hiddenRankingPersistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wp08-context-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EdgeTabStore(directory: root, legacyBallVisible: true)
        let first = item(0, [])
        let hidden = item(1, [chrome])
        let last = item(2, [figma])
        for value in [first, hidden, last] { _ = try store.upsert(value) }
        let file = root.appendingPathComponent("edge-tabs.json")
        let source = try Data(contentsOf: file)
        let initialDate = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        var context = EdgeAppContext(ownBundleID: own)
        for app in [figma, own, chrome, own, finder, figma] {
            _ = context.activate(app)
            _ = store.items(in: library).filter { context.admits($0) }
        }
        try expect(try Data(contentsOf: file) == source &&
                   file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == initialDate,
                   "front-app selection and filtering do not rewrite the actual metadata file")

        let moved = context.moved(last.tabID, by: -1, among: store.items(in: library))
        let committed = try store.updatePlacement(items: moved)
        let reopened = EdgeTabStore(directory: root, legacyBallVisible: true)
        try expect(committed && reopened.item(for: hidden.identity) == hidden &&
                   reopened.items(in: library).map(\.tabID) == [last.tabID, hidden.tabID, first.tabID],
                   "real reorder commit keeps the hidden row unmodified across a fresh read")
        print("PASS disk metadata bytes/mtime unchanged on activation and hidden row persisted after visible reorder")
    }

    private static func sampledSimulatedActivation() throws {
        var context = EdgeAppContext(ownBundleID: own)
        let rows = (0..<36).map { item($0, $0.isMultiple(of: 3) ? [] : ($0.isMultiple(of: 2) ? [figma] : [chrome])) }
        var timings: [Double] = []
        var matches = 0
        let sequence = [figma, own, chrome, own, finder]
        for i in 0..<1_200 {
            let started = ProcessInfo.processInfo.systemUptime
            _ = context.activate(sequence[i % sequence.count])
            matches += rows.filter { context.admits($0) }.count
            timings.append((ProcessInfo.processInfo.systemUptime - started) * 1_000)
        }
        let sorted = timings.sorted()
        try expect(matches > 0 && sorted.last! <= 150, "simulated state selection and filtering take at most 150ms")
        print(String(format: "PASS 1,200 simulated policy updates, p95 %.4f ms, max %.4f ms; AppKit measured separately",
                     sorted[Int(Double(sorted.count) * 0.95)], sorted.last!))
    }

    private static func ordered(_ rows: [EdgeTabItem]) -> [EdgeTabItem] {
        rows.sorted { ($0.orderIndex, $0.tabID.uuidString) < ($1.orderIndex, $1.tabID.uuidString) }
    }

    private static func replacing(_ changed: [EdgeTabItem], in original: [EdgeTabItem]) -> [EdgeTabItem] {
        let replacement = Dictionary(uniqueKeysWithValues: changed.map { ($0.tabID, $0) })
        return original.map { replacement[$0.tabID] ?? $0 }
    }

    private static func item(_ order: Int, _ apps: [String], edge: EdgeTabSide = .right, display: String = "main") -> EdgeTabItem {
        .init(libraryID: library, noteID: UUID(), label: "边签", preferredEdge: edge, orderIndex: order,
              displayKey: display, boundAppBundleIDs: apps)
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw CheckFailure(message: message) }
    }

    private struct CheckFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
