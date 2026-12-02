"""Add read-only AppKit state probes and counters to an isolated WP07 source clone."""
from pathlib import Path
import shutil
import sys

repo = Path(sys.argv[1]).resolve()
test_folder = repo.parent
if not (test_folder.name.startswith("floatnotes-wp07-integration.")
        and str(test_folder.parent) in {"/tmp", "/private/tmp"}):
    raise SystemExit("expected a scoped WP07 integration source copy")

sources = repo / "Sources/FloatNotes"


def insert_after(name, token, addition):
    path = sources / name
    before = path.read_text()
    if before.count(token) != 1:
        raise SystemExit(f"instrumentation marker count invalid {name} {token!r}")
    path.write_text(before.replace(token, token + addition, 1))


shutil.copy2(Path(__file__).with_name("EdgeStage.swift"), sources / "WP07EdgeStage.swift")
insert_after("NoteStore.swift", 'func saveFrame(_ rect: NSRect, for id: String) {',
             '\n        WP07EdgeCounters.shared.recordFrameSubmission(); ')
insert_after("WindowFramePersistence.swift", 'if defaults.string(forKey: key) != next.value.value {',
             '\n                WP07EdgeCounters.shared.recordFrameWrite()')
insert_after("EdgeTabStore.swift", 'private func write(_ state: State) throws {',
             '\n        WP07EdgeCounters.shared.recordEdgeWrite()')
insert_after("NoteStore.swift", 'private func writeNow(_ id: String, _ text: String, expected: ReversibleOperation.Snapshot) -> Bool {',
             '\n        WP07EdgeCounters.shared.recordNoteWrite()')
insert_after("NoteStore.swift", 'func rememberOpenNotes(_ ids: [String]) {',
             '\n        WP07EdgeCounters.shared.recordSessionWrite()')
insert_after("ReversibleOperation.swift", 'private func write(_ record: Record) throws {',
             '\n        WP07EdgeCounters.shared.recordWALWrite()')
insert_after("EdgeTabCoordinator.swift", '    private var tickTimer: Timer?',
             '\n    private var wp10PointerSamplingPaused = false')
insert_after("EdgeTabCoordinator.swift", '    private func wakeInteraction() {',
             '\n        guard !wp10PointerSamplingPaused else { return }')

with (sources / "NoteStore.swift").open("a") as out:
    out.write("""
extension NoteStore {
    // Exclude independent scheduled autosave while measuring context-triggered writes.
    func wp08HoldScheduledAutosave() {
        flushTimer?.invalidate()
        flushTimer = nil
    }
}
""")

with (sources / "NotePanel.swift").open("a") as out:
    out.write("""
extension NotePanel {
    var wp07RenderedAppearance: ResolvedNoteAppearance? { renderedNoteAppearance }
}
""")

with (sources / "EdgeTabCoordinator.swift").open("a") as out:
    out.write(r"""
import WebKit

@MainActor
extension EdgeTabs {
    func wp09Ear(_ item: EdgeTabItem) -> EdgeEarView? { ears[.note(item.tabID)]?.view }

    func wp10Progress(_ item: EdgeTabItem) -> TodoProgress? { noteInfo[item.tabID]?.todoProgress }
    func wp10HasNoteSummary(_ item: EdgeTabItem) -> Bool { noteInfo[item.tabID]?.summary.isEmpty == false }
    var wp10Summary: EdgeSummaryView? { preview?.contentView as? EdgeSummaryView }
    func wp10PausePointerSampling() {
        wp10PointerSamplingPaused = true
        stopInteractionTimer()
    }

    var wp11RailIsAnimating: Bool { railDisplayLink != nil }
    var wp11InteractionIsSampling: Bool { tickTimer != nil }
    var wp11HasWaveMonitors: Bool { railGlobalPointer != nil && railLocalPointer != nil }
    var wp11RailSlotCount: Int { railSlots.count }
    func wp11UseReduceMotion(_ enabled: Bool) {
        reduceMotion = enabled
        stopRailMotion(restore: true)
        updateRailPointerMonitoring()
    }

    func wp11Center(for tab: EdgeTabItem) -> CGPoint? {
        railSlots.first { $0.id == .note(tab.tabID) }.map { CGPoint(x: $0.restFrame.midX, y: $0.restFrame.midY) }
    }

    func wp11Frames(for tab: EdgeTabItem) -> (rest: CGRect, cap: CGFloat, actual: CGRect)? {
        guard let slot = railSlots.first(where: { $0.id == .note(tab.tabID) }),
              let window = ears[slot.id]?.surface, window.isVisible else { return nil }
        return (slot.restFrame, slot.maximumWidth, window.frame)
    }

    func wp11StepStack(at point: CGPoint, delta: TimeInterval) {
        _ = applyRailMotion(at: point, delta: delta)
    }

    func wp11PaintedHit(at point: CGPoint) -> UUID? {
        guard case .note(let tabID) = railUnderPointer(point)?.id else { return nil }
        return tabID
    }

    var wp11ControlWidths: [CGFloat] {
        railSlots.filter {
            if case .note = $0.id { return false }
            return true
        }.compactMap { ears[$0.id]?.surface.frame.width }
    }

    func wp11SimulateAppContext(_ bundleID: String) {
        frontApplicationDidActivate(bundleID)
    }

    func wp11HoverDiagnostics(for item: EdgeTabItem) -> String {
        let point = NSEvent.mouseLocation
        let hit = target(at: point)?.tabID == item.tabID
        let mode = wp07Probe(item.identity)
        return "pointer=\(point) targetMatched=\(hit) state=\(mode.state) preview=\(String(describing: mode.previewFrame)) ear=\(String(describing: mode.tabFrame)) pending=\(interaction.hasPendingHover) timer=\(tickTimer != nil)"
    }

    var wp09NonTargetRegistrations: Int {
        ears.filter { key, ear in
            if case .note = key { return false }
            return !ear.view.registeredDraggedTypes.isEmpty
        }.count
    }

    func wp08Hover(_ item: EdgeTabItem) -> Bool {
        guard let target = wp08Target(item) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        interaction.resetPointerEntry(over: nil)
        interaction.pointer(over: target, insidePeek: true, now: now)
        interaction.pointer(over: target, insidePeek: true, now: now + EdgeTabInteraction.hoverDelay)
        syncPage()
        return preview?.isVisible == true && previewControl?.surface.isVisible == true
    }

    func wp08Lock(_ item: EdgeTabItem) {
        if let target = wp08Target(item) { lock(target) }
    }

    var wp08PeekWindowNumber: Int? { preview?.isVisible == true ? preview?.windowNumber : nil }
    var wp08PeekControlWindowNumber: Int? { previewControl?.surface.isVisible == true ? previewControl?.surface.windowNumber : nil }
    var wp08HasRankDraft: Bool { rank != nil && rankOrder != nil }

    func wp08StartRank(_ item: EdgeTabItem) -> CGPoint? {
        setArranging(true)
        guard let column = columns.first(where: { $0.tabs.contains { $0.item.tabID == item.tabID } }),
              let frame = column.tabs.first(where: { $0.item.tabID == item.tabID })?.frame else { return nil }
        let start = CGPoint(x: frame.midX, y: frame.midY)
        beginRank(display: column.displayKey, edge: column.edge, tabID: item.tabID, point: start)
        return rank == nil ? nil : start
    }

    func wp08MoveRank(to point: CGPoint) { drag(to: point) }
    func wp08ReleaseRank(at point: CGPoint) { release(at: point) }

    private func wp08Target(_ item: EdgeTabItem) -> Target? {
        columns.first { $0.tabs.contains { $0.item.tabID == item.tabID } }.map {
            Target(tabID: item.tabID, displayKey: $0.displayKey)
        }
    }

    func wp07Probe(_ identity: NoteAppearanceIdentity) -> WP07EdgeStage.Probe {
        let entry = byID.values.first(where: { $0.identity == identity })
        let ear = entry.flatMap { ears[.note($0.tabID)]?.surface }.flatMap { $0.isVisible ? $0 : nil }
        let phase: WP07EdgeStage.Phase
        switch interaction.state {
        case .resting: phase = .resting
        case .peeking: phase = .peeking
        case .locked: phase = .locked
        }

        func hasWebView(_ view: NSView?) -> Bool {
            guard let view else { return false }
            return view is WKWebView || view.subviews.contains(where: { hasWebView($0) })
        }
        let passive = ear.map { !$0.canBecomeKey && !$0.ignoresMouseEvents && $0.level == .floating } ?? false
        let lightweight = preview.map {
            $0.contentView is EdgeSummaryView && $0.ignoresMouseEvents && !$0.canBecomeKey
                && !$0.isKeyWindow && !hasWebView($0.contentView)
        } ?? false
        let ghostPassive = ghost.map { $0.ignoresMouseEvents && !$0.canBecomeKey } ?? false
        return .init(state: phase, tabFrame: ear?.frame, tabWindow: ear?.windowNumber,
                     tabColor: entry.flatMap { noteInfo[$0.tabID].map { Self.hex($0.color) } },
                     tabPassive: passive, previewFrame: preview?.frame,
                     previewLightweight: lightweight, previewStyle: (preview?.contentView as? EdgeSummaryView)?.style,
                     ghost: ghost != nil, ghostPassive: ghostPassive,
                     launcherVisible: hasLauncher)
    }
}
""")
