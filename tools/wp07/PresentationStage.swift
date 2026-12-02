// Linked only into the isolated native integration app by prepare.py.
import AppKit

@MainActor
enum WP11PresentationStage {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let noteTitle = "WP11 motion target"
    private static let initial = "# WP11 exercise\n\n- [ ] One\n- [x] Two\n"

    static func run() async throws {
        guard let display = NSScreen.main else { throw Failure(message: "a graphical display is required") }
        guard CGPreflightPostEventAccess() else {
            throw Failure(message: "no existing authorization for the isolated mouse-move replay")
        }
        let edges = EdgeTabs.shared
        let notes = NoteStore.shared
        let originalPointer = NSEvent.mouseLocation
        defer { try? postPointer(originalPointer) }
        let far = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        try await move(to: far)
        edges.wp11UseReduceMotion(false)
        try testAppearancePicker(edges)
        try require(edges.setEarStyle(.ribbonBookmark), "select an independent material preference")
        edges.setBallMode(.dockedTail)
        let note = try seedNote(title: noteTitle, caption: "工作", order: 0, point: far)
        let neighbor = try seedNote(title: "WP11 motion neighbor", caption: "参考", order: 1, point: far)
        guard var action = edges.optionsForAction(at: far) else { throw Failure(message: "isolated AI action slot") }
        action.preferredEdge = .right
        action.orderIndex = 2
        action.label = "整理"
        action.aiAction = .init(preset: .summarize)
        edges.updateItem(action)
        for index in 3...6 {
            _ = try seedNote(title: "WP11 filler \(index)", caption: "草稿", order: index, point: far)
        }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let key = NSApp.keyWindow?.windowNumber
        try await wait("load the existing background task summary") {
            edges.wp10Progress(note) == TodoProgress(completed: 1, total: 2)
        }

        for presentation in EdgeEarPresentation.allCases {
            try require(edges.setEarPresentation(presentation), "hot-switch shape to \(presentation.rawValue)")
            try await wait("tight rest windows for \(presentation.rawValue)") {
                guard let actual = edges.wp11Frames(for: note) else { return false }
                return actual.actual == actual.rest && actual.actual.width == presentation.restWidth &&
                    (!presentation.isHorizontal || actual.actual.height == presentation.height) && !edges.wp11RailIsAnimating
            }
            guard let ear = edges.wp09Ear(note), let ai = edges.wp09Ear(action), let anchor = edges.wp11Frames(for: note) else {
                throw Failure(message: "actual AppKit note and AI panels")
            }
            try require(edges.preferences?.earStyle == .ribbonBookmark &&
                        edges.wp11HasWaveMonitors == (presentation == .horizontalWave),
                        "shape switch retains material and limits mouse monitors to A")
            try require(ear.window?.canBecomeKey == false && ai.window?.canBecomeMain == false &&
                        edges.wp09NonTargetRegistrations == 0 && edges.wp11RailSlotCount == 8,
                        "six direct rails, overflow and launcher remain independent quiet windows")
            try require(edges.wp11ControlWidths.count == 2 &&
                        edges.wp11ControlWidths.allSatisfy { $0 == presentation.widths(isControl: true).rest },
                        "launch and overflow controls use the resting width of the selected presentation")
            // Probe beyond the compositor shadow but inside the area a
            // incorrectly parked 196 pt window would occupy in form A.
            let outside = CGPoint(x: anchor.actual.minX - 56, y: anchor.actual.midY)
            if let window = ear.window {
                try await wait("WindowServer has no transparent outside interception after compositing") {
                    NSWindow.windowNumber(at: outside, belowWindowWithWindowNumber: 0) != window.windowNumber
                }
            }
            try await testBookmarkStack(note, neighbor, presentation: presentation)
            try await testDrop(ear: ear, ai: ai, presentation: presentation)
        }
        try require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && NSApp.keyWindow?.windowNumber == key,
                    "four switches and four native drag writes preserve frontmost PID and key window")

        try require(notes.replaceAll(noteTitle, with: initial.replacingOccurrences(of: "[ ]", with: "[x]")),
                    "update a checkbox through the real note store")
        try await wait("live task count reaches 2/2") {
            edges.wp09Ear(note)?.accessibilityLabel() == TodoProgress(completed: 2, total: 2).accessibilityLabel(for: noteTitle)
        }

        try require(edges.setEarPresentation(.horizontalWave), "enable A for actual pointer replay")
        let current = try known(edges.wp11Frames(for: note), "wave rest frame")
        let next = try known(edges.wp11Frames(for: neighbor), "wave neighbor frame")
        let hover = CGPoint(x: current.rest.midX, y: current.rest.midY)
        let approach = CGPoint(x: current.rest.minX - 56, y: current.rest.midY)
        let writes = WP07EdgeCounters.shared.read()
        if let window = edges.wp09Ear(note)?.window {
            try await wait("approach starts outside the resting A window") {
                NSWindow.windowNumber(at: approach, belowWindowWithWindowNumber: 0) != window.windowNumber
            }
        }
        try await move(to: approach)
        try await wait("passive pointer monitor starts A from outside its window") {
            edges.wp11RailIsAnimating && (edges.wp11Frames(for: note)?.actual.width ?? 0) > current.rest.width + 5
        }
        try await move(to: hover)
        try await wait("A tracks the active paper and leaves the next window at rest") {
            edges.wp11RailIsAnimating && (edges.wp11Frames(for: note)?.actual.width ?? 0) > current.rest.width + 12 &&
                edges.wp11Frames(for: neighbor)?.actual == next.rest
        }
        do {
            try await wait("real Peek stays inward of the moving note ear") {
                guard let ear = edges.wp11Frames(for: note)?.actual,
                      let peek = edges.wp07Probe(note.identity).previewFrame else { return false }
                return peek.maxX <= ear.minX
            }
        } catch {
            print("TRACE \(edges.wp11HoverDiagnostics(for: note))")
            throw error
        }
        try await move(to: far)
        try await wait("outside pointer closes Peek and the actual display link stops") {
            !edges.wp11RailIsAnimating && !edges.wp11InteractionIsSampling && edges.wp11Frames(for: note)?.actual == current.rest &&
                edges.wp11Frames(for: neighbor)?.actual == next.rest && edges.wp08PeekWindowNumber == nil
        }
        try require(WP07EdgeCounters.shared.read() == writes &&
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && NSApp.keyWindow?.windowNumber == key,
                    "wave, peek and collapse produce zero storage writes and no activation")

        try await testCompact(note: note, pointer: far)
        try await testReduceMotion(note: note, neighbor: neighbor, pointer: far)
        try await testGlassBackdrop(note: note, neighbor: neighbor, pointer: far)
        try await testContext(note: note, launchPoint: far)
        try await testPrivacy(note: note)
        print("WP11 native PASS · 4 native shapes · 4 note drop writebacks · A display link and Peek · quiet compact and reduced motion · WP08 context · WP10 progress · synchronous privacy stop")
    }

    static func testAppearancePicker(_ edges: EdgeTabs) throws {
        let picker = edges.makeAppearancePicker()
        let otherPicker = edges.makeAppearancePicker()
        guard let choices = picker.accessibilityChildren() as? [NSButton],
              let mirrors = otherPicker.accessibilityChildren() as? [NSButton],
              choices.count == 16, mirrors.count == 16 else { throw Failure(message: "16 accessible appearance choices") }
        for (row, presentation) in EdgeEarPresentation.allCases.enumerated() {
            for (column, style) in EdgeEarStyle.allCases.enumerated() {
                let index = row * 4 + column
                let previous = edges.preferences
                let changed = previous?.earStyle != style || previous?.earPresentation != presentation
                let writes = WP07EdgeCounters.shared.read().edgeWrites
                try require(choices[index].accessibilityPerformPress(), "apply appearance from its real picker")
                let saved = EdgeTabStore(legacyBallVisible: false).preferences
                try require(saved.earStyle == style && saved.earPresentation == presentation &&
                            WP07EdgeCounters.shared.read().edgeWrites == writes + (changed ? 1 : 0),
                            "the selected pair persists together in a single write")
                let selected = mirrors.indices.filter { (mirrors[$0].accessibilityValue() as? NSNumber)?.boolValue == true }
                try require(selected == [index], "open pickers agree about the current pair")
            }
        }
    }

    static func testBookmarkStack(_ upper: EdgeTabItem, _ lower: EdgeTabItem, presentation: EdgeEarPresentation) async throws {
        let edges = EdgeTabs.shared
        let upperFrame = try known(edges.wp11Frames(for: upper)?.rest, "upper bookmark")
        let lowerFrame = try known(edges.wp11Frames(for: lower)?.rest, "lower bookmark")
        let overlap = upperFrame.intersection(lowerFrame)
        try require(!overlap.isNull && overlap.height == EdgeTabLayout.stackOverlap(for: presentation),
                    "the two real windows overlap at their paper margins")
        let shared = CGPoint(x: overlap.midX, y: overlap.midY)
        let inside = CGPoint(x: lowerFrame.midX, y: lowerFrame.midY)
        let far = CGPoint(x: lowerFrame.midX + (lower.preferredEdge == .left ? 400 : -400), y: lowerFrame.midY)
        let upperWindow = try known(edges.wp09Ear(upper)?.window?.windowNumber, "upper window number")
        let lowerWindow = try known(edges.wp09Ear(lower)?.window?.windowNumber, "lower window number")
        func waitForWindow(_ window: Int, label: String) async throws {
            CATransaction.flush()
            try await wait(label) {
                NSWindow.windowNumber(at: shared, belowWindowWithWindowNumber: 0) == window
            }
        }
        let writes = WP07EdgeCounters.shared.read()
        edges.wp11StepStack(at: far, delta: 4)
        try require(edges.wp11PaintedHit(at: shared) == upper.tabID, "resting overlap belongs to the upper paper")
        try await waitForWindow(upperWindow, label: "WindowServer puts the upper bookmark in front at rest")
        edges.wp11StepStack(at: inside, delta: 4)
        let opened = try known(edges.wp11Frames(for: lower)?.actual, "expanded lower bookmark")
        let targetWidth = try known(edges.wp11Frames(for: lower)?.cap, "screen-limited bookmark width")
        let edgeFixed = lower.preferredEdge == .left ? opened.minX == lowerFrame.minX : opened.maxX == lowerFrame.maxX
        try require(opened.width == targetWidth && edgeFixed && opened.minY == lowerFrame.minY &&
                    opened.height == lowerFrame.height && edges.wp11Frames(for: upper)?.actual == upperFrame,
                    "only the hovered bookmark grows inwards from the fixed edge")
        edges.wp11StepStack(at: shared, delta: 0)
        try require(edges.wp11PaintedHit(at: shared) == lower.tabID,
                    "the raised bookmark keeps the shared strip for clicks and drops")
        try await waitForWindow(lowerWindow, label: "WindowServer puts the hovered bookmark in front")
        edges.wp11StepStack(at: far, delta: 4)
        try require(edges.wp11Frames(for: lower)?.actual == lowerFrame &&
                    edges.wp11PaintedHit(at: shared) == upper.tabID &&
                    WP07EdgeCounters.shared.read() == writes,
                    "leaving restores paper order and geometry without storage writes")
        try await waitForWindow(upperWindow, label: "WindowServer restores the resting order")
    }

    private static func testDrop(ear: EdgeEarView, ai: EdgeEarView, presentation: EdgeEarPresentation) async throws {
        let text = "WP11 isolated drop \(presentation.rawValue)"
        let board = NSPasteboard(name: .init("wp11-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let source = NSPasteboardItem()
        guard source.setString(text, forType: .string) else { throw Failure(message: "isolated text item") }
        board.clearContents()
        guard board.writeObjects([source]) else { throw Failure(message: "isolated text pasteboard") }
        let noteDrag = WP09DraggingInfo(view: ear, pasteboard: board)
        let aiDrag = WP09DraggingInfo(view: ai, pasteboard: board)
        let before = WP07EdgeCounters.shared.read()
        let center = noteDrag.draggingLocation
        let cut = (0..<Int(ear.bounds.width)).lazy
            .map { CGPoint(x: CGFloat($0) + 0.5, y: ear.bounds.midY) }
            .first { !ear.containsDropPoint($0) }
        let outside = cut ?? CGPoint(x: ear.bounds.maxX + 3, y: ear.bounds.midY)
        noteDrag.draggingLocation = ear.convert(outside, to: nil)
        try require(ear.draggingEntered(noteDrag).isEmpty && !ear.showsDropHighlight,
                    "the drawn notch or outside point refuses a drop")
        noteDrag.draggingLocation = center
        try require(ear.draggingEntered(noteDrag) == .copy && ear.showsDropHighlight, "note target highlights on a real accepted view")
        try require(ai.draggingEntered(aiDrag) == .copy && ai.showsDropHighlight, "AI target highlights on a real accepted view")
        ear.draggingExited(noteDrag)
        ai.draggingExited(aiDrag)
        try require(!ear.showsDropHighlight && !ai.showsDropHighlight && WP07EdgeCounters.shared.read() == before,
                    "both highlights clear, with zero hover write")
        try require(ear.prepareForDragOperation(noteDrag) && ear.performDragOperation(noteDrag),
                    "release invokes the production note drop route")
        try await wait("real WAL-backed Markdown append in \(presentation.rawValue)") { NoteStore.shared.load(noteTitle).contains(text) }
        try require(WP07EdgeCounters.shared.read().walWrites > before.walWrites, "drop recorded via the WAL")
    }

    private static func testCompact(note: EdgeTabItem, pointer: CGPoint) async throws {
        let edges = EdgeTabs.shared
        edges.toggleCompact()
        for presentation in EdgeEarPresentation.allCases {
            try require(edges.setEarPresentation(presentation), "switch shape inside compact mode")
            try require(edges.wp11Frames(for: note)?.actual.width == 12 &&
                        edges.wp11ControlWidths.allSatisfy { $0 == 12 } && !edges.wp11HasWaveMonitors,
                        "compact geometry is 12 pt for \(presentation.rawValue)")
        }
        let compactCenter = try known(edges.wp11Center(for: note), "compact hover coordinate")
        try await move(to: compactCenter)
        try await Task.sleep(for: .milliseconds(50))
        try require(!edges.wp11RailIsAnimating && edges.wp11Frames(for: note)?.actual.width == 12, "compact hover never starts motion")
        try await move(to: pointer)
        edges.dismissSidePage()
        edges.toggleCompact()
    }

    private static func testReduceMotion(note: EdgeTabItem, neighbor: EdgeTabItem, pointer: CGPoint) async throws {
        let edges = EdgeTabs.shared
        edges.wp11UseReduceMotion(true)
        try require(edges.setEarPresentation(.horizontalWave) && !edges.wp11HasWaveMonitors, "reduced A immediately unregisters global and local wave input")
        let center = try known(edges.wp11Center(for: note), "reduced hover coordinate")
        try await move(to: center)
        try await wait("Reduce Motion opens exactly one native panel without a display link") {
            let actual = edges.wp11Frames(for: note)
            return actual?.actual.width == actual?.cap && (actual?.actual.width ?? 0) > 18 &&
                edges.wp11Frames(for: neighbor)?.actual.width == 18 && !edges.wp11RailIsAnimating
        }
        try await move(to: pointer)
        edges.dismissSidePage()
        edges.wp11UseReduceMotion(false)
    }

    private static func testContext(note: EdgeTabItem, launchPoint: CGPoint) async throws {
        let edges = EdgeTabs.shared
        let allowed = "com.floatnotes.wp11.context-alpha"
        let blocked = "com.floatnotes.wp11.context-beta"
        edges.wp11SimulateAppContext(allowed)
        try require(edges.setAppBindings([allowed], for: note.identity, expectedTabID: note.tabID), "bind the native anchor to a scoped app context")
        let center = try known(edges.wp11Center(for: note), "app-bound hover coordinate")
        try await move(to: center)
        try await wait("app-bound wave and its Peek become active") {
            (edges.wp11Frames(for: note)?.actual.width ?? 0) > 29 && edges.wp08PeekWindowNumber != nil
        }
        let before = WP07EdgeCounters.shared.read()
        edges.wp11SimulateAppContext(blocked)
        try require(edges.wp09Ear(note) == nil && edges.wp08PeekWindowNumber == nil &&
                    WP07EdgeCounters.shared.read() == before, "external context synchronously removes the ear and does not write")
        try await move(to: launchPoint)
        edges.wp11SimulateAppContext(allowed)
        try require(edges.wp11Frames(for: note)?.actual.width == 18, "returning context restores an unexpanded rail")
        try require(edges.setAppBindings([], for: note.identity, expectedTabID: note.tabID), "restore global accessibility for the fixture note")
    }

    private static func testGlassBackdrop(note: EdgeTabItem, neighbor: EdgeTabItem, pointer: CGPoint) async throws {
        let edges = EdgeTabs.shared
        try require(edges.setEarStyle(.jadePlaque) && edges.setEarPresentation(.horizontalGlass),
                    "select the native C jade combination")
        try require(edges.wp09Ear(note)?.hasNativeMaterialBackdrop == true, "live AppKit jade has a native material backdrop")
        let center = try known(edges.wp11Center(for: note), "glass hover coordinate")
        try await move(to: center)
        try await wait("C uses only its hovered panel while the native breathing driver is active") {
            edges.wp11RailIsAnimating && !edges.wp11HasWaveMonitors &&
                (edges.wp11Frames(for: note)?.actual.width ?? 0) > 135 &&
                edges.wp11Frames(for: neighbor)?.actual.width == 120
        }
        try await move(to: pointer)
        try await wait("C stops the native breathing driver on return to rest") {
            !edges.wp11RailIsAnimating && edges.wp11Frames(for: note)?.actual.width == 120
        }
        try require(edges.setEarPresentation(.horizontalWave), "return to A for context and privacy checks")
    }

    private static func testPrivacy(note: EdgeTabItem) async throws {
        let edges = EdgeTabs.shared
        let center = try known(edges.wp11Center(for: note), "privacy hover coordinate")
        try await move(to: center)
        try await wait("wave active before privacy transition") { edges.wp11RailIsAnimating && (edges.wp11Frames(for: note)?.actual.width ?? 0) > 26 }
        let former = try known(edges.wp09Ear(note), "retained note view for AX verification")
        TeleprompterCoordinator.shared.emergencyHide()
        try require(!MeetingPrivacyShield.allowsSensitivePresentation && edges.wp09Ear(note) == nil &&
                    !edges.wp11RailIsAnimating && !edges.wp11HasWaveMonitors && edges.wp11RailSlotCount == 0 &&
                    edges.wp10Progress(note) == nil && edges.wp08PeekWindowNumber == nil && former.window?.isVisible != true,
                    "privacy synchronously stops all animation and removes windows, rail slots and progress")
        try require(former.accessibilityLabel() == noteTitle, "previous view no longer exposes sensitive AX count")
    }

    private static func seedNote(title: String, caption: String, order: Int, point: CGPoint) throws -> EdgeTabItem {
        let notes = NoteStore.shared
        let id = try notes.createEmptyNote(named: title)
        try require(notes.replaceAll(id, with: initial), "seed isolated Markdown")
        let identity = try known(notes.appearanceIdentity(for: id), "identity for isolated note")
        var item = try known(EdgeTabs.shared.optionsFor(identity, at: point, title: title), "safe display for isolated note")
        item.preferredEdge = .right
        item.orderIndex = order
        item.label = caption
        EdgeTabs.shared.updateItem(item)
        return item
    }

    private static func move(to point: CGPoint) async throws {
        let before = NSEvent.mouseLocation
        for _ in 0..<3 {
            try postPointer(point)
            for _ in 0..<12 {
                let actual = NSEvent.mouseLocation
                if abs(actual.x - point.x) <= 2 && abs(actual.y - point.y) <= 2 {
                    print("PASS synthetic mouse location reaches \(point) (actual \(actual))")
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        throw Failure(message: "synthetic mouse move \(before) → \(point) finished at \(NSEvent.mouseLocation)")
    }

    private static func postPointer(_ point: CGPoint) throws {
        guard let main = NSScreen.screens.first, NSScreen.screens.contains(where: { $0.frame.contains(point) }),
              let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved,
                                  mouseCursorPosition: CGPoint(x: point.x, y: main.frame.maxY - point.y), mouseButton: .left)
        else { throw Failure(message: "cannot post the isolated mouse move within a known screen") }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private static func wait(_ message: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now >= deadline { throw Failure(message: message) }
            try await Task.sleep(for: .milliseconds(15))
        }
        print("PASS \(message)")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message: message) }
        print("PASS \(message)")
    }

    private static func known<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message: message) }
        return value
    }
}
