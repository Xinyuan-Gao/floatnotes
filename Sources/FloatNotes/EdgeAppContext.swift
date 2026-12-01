import Foundation

/// Session-only context. Activating XuanPage keeps the last external app selected.
struct EdgeAppContext: Sendable {
    private let ownBundleID: String?
    private(set) var frontApp: String?
    private(set) var previousFrontApp: String?

    init(ownBundleID: String?) {
        self.ownBundleID = EdgeTabItem.canonicalAppBundleID(ownBundleID)
    }

    var activeContextBundleID: String? {
        if let ownBundleID, frontApp == ownBundleID { return previousFrontApp }
        return frontApp
    }

    @discardableResult
    mutating func activate(_ bundleID: String?) -> Bool {
        let previousContext = activeContextBundleID
        frontApp = EdgeTabItem.canonicalAppBundleID(bundleID)
        if let frontApp, frontApp != ownBundleID { previousFrontApp = frontApp }
        return previousContext != activeContextBundleID
    }

    func admits(_ item: EdgeTabItem) -> Bool {
        item.isAvailableInRail && item.isVisible(in: activeContextBundleID)
    }

    /// Only visible items can exchange order slots. Hidden rows remain exactly as stored.
    func moved(_ id: UUID, by offset: Int, among items: [EdgeTabItem]) -> [EdgeTabItem] {
        guard let item = items.first(where: { $0.tabID == id }), admits(item) else { return [] }
        let ordered = items.filter { $0.displayKey == item.displayKey && $0.preferredEdge == item.preferredEdge && admits($0) }
            .sorted {
                if $0.orderIndex != $1.orderIndex { return $0.orderIndex < $1.orderIndex }
                return $0.tabID.uuidString < $1.tabID.uuidString
            }
        guard let from = ordered.firstIndex(where: { $0.tabID == id }) else { return [] }
        let to = from + min(max(offset, -from), ordered.count - 1 - from)
        guard from != to else { return [] }

        var slots = ordered.map(\.orderIndex)
        // Older libraries can have tied slots. Give these visible rows a strict
        // order without changing any hidden row or its binding.
        if Set(slots).count != slots.count {
            let start = min(ordered[0].orderIndex, Int.max - (slots.count - 1))
            slots = slots.indices.map { start + $0 }
        }
        var reordered = ordered
        reordered.insert(reordered.remove(at: from), at: to)
        return zip(reordered, slots).compactMap { row, slot in
            guard row.orderIndex != slot else { return nil }
            var changed = row
            changed.orderIndex = slot
            return changed
        }
    }
}
