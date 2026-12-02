import AppKit
import QuartzCore

/// Owns the onscreen edge surfaces and one edge page. Display fallbacks are session-only.
final class EdgeTabs: NSObject {
    static let shared = EdgeTabs()
    private let appearancePickers = NSHashTable<EdgeAppearancePicker>.weakObjects()

    typealias Target = EdgeTabInteraction.Target
    typealias Topology = EdgeTabLayout.Topology
    typealias Column = EdgeTabLayout.Column
    typealias Attachment = EdgeTabLayout.Attachment

    struct NoteInfo {
        let id: String
        let summary: String
        let color: NSColor
        let todoProgress: TodoProgress?
    }

    private struct Ear {
        let surface: EdgeEarSurface
        let view: EdgeEarView
    }

    private enum EarID: Hashable {
        case note(UUID), overflow(String, EdgeTabSide), launcher(String, EdgeTabSide)
    }
    private typealias RailMotion = EdgeEarMotion<EarID>

    enum MoveEnd {
        case ordinary, attach(Attachment), restoreSidePage, detachSidePage
    }

    private struct Move {
        let id: UUID
        weak var panel: NotePanel?
        var dwell = EdgeFlickDwell()
        var candidate: Attachment?
    }

    private struct Rank {
        let anchor: DisplayAnchor
        let column: Column
        let items: [EdgeTabItem]
        var drag: EdgeRankDrag
    }

    private var store: EdgeTabStore?
    private var libraryID: UUID?
    private var menuTracking = 0
    private var nativeResize = false
    private var reduceMotion = false
    private var transitioningLibrary = false
    private var dropLibraryGeneration = UUID()
    private var shownPeekInfo: String?
    var preferences: EdgeTabPreferences? { store?.preferences }
    private var earStyle: EdgeEarStyle { preferences?.earStyle ?? .tornPaper }
    private var earPresentation: EdgeEarPresentation { preferences?.earPresentation ?? .horizontalWave }
    private var usesCompactTabs: Bool { preferences?.compactTabs == true }
    var isStarted: Bool { store != nil }
    private(set) var interaction = EdgeTabInteraction()
    private var topology: Topology?
    private var columns: [Column] = []
    private var ears: [EarID: Ear] = [:]
    private var railMotion = RailMotion()
    private var railSlots: [RailMotion.Slot] = []
    private var railFrames: [EarID: CGRect] = [:]
    private var railDisplayLink: CADisplayLink?
    private var railLastFrameTime: TimeInterval?
    private var railGlobalPointer: Any?
    private var railLocalPointer: Any?
    private var observedWaveTarget: Target?
    private var hitRailSlots: [RailMotion.Slot] = []
    private var raisedRailID: EarID?
    private var dropRailID: EarID?
    private var motionPresentation = EdgeEarPresentation.verticalSpine
    private var motionCompact = false
    private var byID: [UUID: EdgeTabItem] = [:]
    private var noteInfo: [UUID: NoteInfo] = [:]
    private var summaryGeneration = UUID()
    private var refreshWork: DispatchWorkItem?
    private var appContext = EdgeAppContext(ownBundleID: Bundle.main.bundleIdentifier)
    private var lastDisplayKey: String?
    private var tickTimer: Timer?
    private var preview: EdgePreviewSurface?
    private var previewControl: Ear?
    private var shownPeek: Target?
    private weak var lockedPanel: NotePanel?
    private var shownLock: Target?
    private var pendingClose: Set<NoteAppearanceIdentity> = []
    private var ghost: EdgePreviewSurface?
    private var move: Move?
    private var owner: Target?
    private var pendingTear: Target?
    private var refreshRequested = false
    private var ownerSawRelease = false
    private var systemStops: Set<String> = []
    private var emergency = false
    private var captureDepth = 0
    private var arranging = false
    private var rank: Rank?
    private var rankControl: EdgeRankSurface?
    private var rankOrder: [EdgeTabItem]?
    private var rankAnchor: DisplayAnchor?
    private var onLauncher: ((NSView) -> Void)?
    private var onIndependentLayout: (() -> Void)?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    // An inner nil caches a neutral/missing paper. Each tab still resolves its own index color.
    private var paperColors: [String: NSColor?] = [:]

    var isArranging: Bool { arranging }
    var isEmergencyHidden: Bool { emergency }
    var activeContextBundleID: String? { appContext.activeContextBundleID }
    var currentAppIsPaused: Bool { isPausedHere }
    var applicationHiddenItems: [EdgeTabItem] {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !transitioningLibrary else { return [] }
        return byID.values.filter { !appContext.admits($0) }.sorted(by: Self.order)
    }
    var hasLauncher: Bool { ears.keys.contains { if case .launcher = $0 { return true }; return false } }

    func start(onLauncher: @escaping (NSView) -> Void, onIndependentLayout: @escaping () -> Void) {
        guard store == nil else { return }
        self.onLauncher = onLauncher
        self.onIndependentLayout = onIndependentLayout
        emergency = !MeetingPrivacyShield.allowsSensitivePresentation
        store = EdgeTabStore(legacyBallVisible: Settings.shared.showFloatingBall)
        libraryID = NoteStore.shared.appearanceLibraryID(create: true)
        interaction.clickOnly = preferences?.triggerMode == .clickOnly
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        appContext.activate(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        readTopology()
        refresh()
        resetEntry()
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NoteStore.didChange, on: center) { $0.scheduleRefresh() }
        observe(NoteStore.appearanceDidChange, on: center) { $0.scheduleRefresh() }
        observe(Settings.noteAppearanceDefaultsDidChange, on: center) { $0.scheduleRefresh() }
        observe(NSApplication.didChangeScreenParametersNotification, on: center) { $0.displayBoundary() }
        observe(NSApplication.didHideNotification, on: center) { $0.setSystemStop("hidden", true) }
        observe(NSApplication.didUnhideNotification, on: center) { $0.setSystemStop("hidden", false) }
        observe(NSWorkspace.activeSpaceDidChangeNotification, on: workspace) { $0.displayBoundary() }
        let activation = workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                               object: nil, queue: .main) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontApplicationDidActivate((application ?? NSWorkspace.shared.frontmostApplication)?.bundleIdentifier)
        }
        observations.append((workspace, activation))
        observe(NSWorkspace.willSleepNotification, on: workspace) { $0.setSystemStop("sleep", true) }
        observe(NSWorkspace.didWakeNotification, on: workspace) { $0.setSystemStop("sleep", false) }
        observe(NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, on: workspace) {
            let next = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            guard $0.reduceMotion != next else { return }
            $0.reduceMotion = next
            $0.stopRailMotion(restore: true)
            $0.updateRailPointerMonitoring()
            $0.requestRailFrame()
        }
        observe(NSWorkspace.sessionDidResignActiveNotification, on: workspace) { $0.setSystemStop("session", true) }
        observe(NSWorkspace.sessionDidBecomeActiveNotification, on: workspace) { $0.setSystemStop("session", false) }
        let distributed = DistributedNotificationCenter.default()
        observe(Notification.Name("com.apple.screenIsLocked"), on: distributed) { $0.setSystemStop("lock", true) }
        observe(Notification.Name("com.apple.screenIsUnlocked"), on: distributed) { $0.setSystemStop("lock", false) }
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter, handler: @escaping (EdgeTabs) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { handler(self) }
        }
        observations.append((center, token))
    }

    private func frontApplicationDidActivate(_ bundleID: String?) {
        guard appContext.activate(bundleID) else { return }
        stopRailMotion(restore: true)
        // Cancel a held gesture against the old layout before an eventual mouse-up.
        if arranging { cancelRank(exitMode: true, relayout: false) }
        if owner != nil { interaction.cancelPull() }
        owner = nil
        pendingTear = nil
        cancelWindowMove()
        retractPageOutsideContext()
        readTopology()
        layout(preserveLockedFrame: true)
        resetEntry()
    }

    private func admits(_ target: Target) -> Bool {
        byID[target.tabID].map(appContext.admits) == true
    }

    private func retractPageOutsideContext() {
        guard let target = interaction.state.target, !showsEars || !admits(target) else { return }
        interaction.dismiss()
        let panel = lockedPanel
        lockedPanel = nil
        shownLock = nil
        // Keep the editor in the window manager. Normal autosave and explicit close
        // retain ownership of the draft; this notification only withdraws presentation.
        if let panel {
            let animation = panel.animationBehavior
            panel.animationBehavior = .none
            panel.orderOut(nil)
            panel.animationBehavior = animation
        }
        hidePeek()
    }

    private func readTopology() {
        topology = EdgeTabLayout.Displays.current(frontmostBundleID: activeContextBundleID)
    }

    private var isPausedHere: Bool {
        guard let activeContextBundleID else { return false }
        return preferences?.pausedBundleIDs.contains {
            EdgeTabItem.canonicalAppBundleID($0) == activeContextBundleID
        } == true
    }

    private var showsEars: Bool { MeetingPrivacyShield.allowsSensitivePresentation && !emergency && systemStops.isEmpty && captureDepth == 0 && !isPausedHere && !transitioningLibrary }

    func setEmergencyHidden(_ hidden: Bool) {
        guard emergency != hidden, isStarted else { return }
        emergency = hidden
        if hidden {
            summaryGeneration = UUID()
            noteInfo.removeAll()
        }
        setSuppression(.emergency, hidden)
        if !hidden { refresh() }
        onIndependentLayout?()
    }

    func beginCapture() {
        guard isStarted else { return }
        captureDepth += 1
        if captureDepth == 1 { setSuppression(.capture, true) }
    }

    func endCapture() {
        guard captureDepth > 0 else { return }
        captureDepth -= 1
        if captureDepth == 0 { setSuppression(.capture, false) }
    }

    private func setSystemStop(_ reason: String, _ enabled: Bool) {
        if enabled { systemStops.insert(reason) } else { systemStops.remove(reason) }
        if !enabled { readTopology() }
        setSuppression(.system, !systemStops.isEmpty)
    }

    private func setSuppression(_ reason: EdgeTabInteraction.Suppression, _ enabled: Bool) {
        if enabled {
            stopRailMotion(restore: false)
            NoteWindowManager.shared.cancelFrameInteraction()
            cancelRank(exitMode: true)
            cancelWindowMove()
            owner = nil
            pendingTear = nil
        }
        interaction.setSuppression(reason, enabled: enabled)
        syncPage()
        layout()
        resetEntry()
    }

    private func displayBoundary() {
        stopRailMotion(restore: true)
        cancelRank(exitMode: true)
        cancelWindowMove()
        owner = nil
        pendingTear = nil
        interaction.dismiss()
        syncPage()
        readTopology()
        layout()
        resetEntry()
    }

    func libraryWillChange() {
        guard isStarted else { return }
        dropLibraryGeneration = UUID()
        MainActor.assumeIsolated { EdgeDropAI.hideForMeetingPrivacy() }
        cancelRank(exitMode: true)
        cancelWindowMove()
        owner = nil
        pendingTear = nil
        transitioningLibrary = true
        stopRailMotion(restore: false)
        summaryGeneration = UUID()
        // The manager owns the directory-switch snapshot for these panels.
        lockedPanel?.orderOut(nil)
        lockedPanel = nil
        shownLock = nil
        interaction.dismiss()
        hidePeek()
        hideEars()
        noteInfo.removeAll()
        byID.removeAll()
    }

    func libraryDidChange() {
        guard isStarted else { return }
        transitioningLibrary = false
        libraryID = NoteStore.shared.appearanceLibraryID(create: true)
        refresh()
        resetEntry()
    }

    func externalNotesChanged(_ ids: Set<String>) {
        guard isStarted else { return }
        // Reconcile renamed/deleted notes without minting identities for unrelated files.
        if let id = libraryID, store?.items(in: id).contains(where: {
            $0.tabKind == .note && NoteStore.shared.resolveAppearanceIdentity($0.identity) == nil
        }) == true {
            NoteStore.shared.reconcileExistingAppearanceIDs(ids)
        }
        scheduleRefresh()
    }

    func noteTrashed(_ identity: NoteAppearanceIdentity) {
        guard let store else { return }
        change { try store.remove(identity) }
    }

    func panelClosed(_ panel: NotePanel) {
        guard lockedPanel === panel else { return }
        lockedPanel = nil
        shownLock = nil
        if case .locked = interaction.state { interaction.dismiss() }
        syncPage()
    }

    func item(for identity: NoteAppearanceIdentity) -> EdgeTabItem? { store?.item(for: identity) }

    func noteTab(for identity: NoteAppearanceIdentity) -> EdgeTabItem? {
        guard let item = item(for: identity), item.tabKind == .note else { return nil }
        return item
    }

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func refresh() {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !emergency, let store else { return }
        if nativeResize || move != nil || rank != nil || owner != nil || NoteWindowManager.shared.isTrackingWindowGeometry {
            refreshRequested = true
            return
        }
        refreshRequested = false
        let manager = NoteWindowManager.shared
        guard !manager.isChangingNotesDirectory else { return }
        libraryID = NoteStore.shared.appearanceLibraryID()
        let entries = libraryID.map(store.items(in:)) ?? []
        var nextInfo: [UUID: NoteInfo] = [:]
        var nextItems: [UUID: EdgeTabItem] = [:]
        var sources: [(UUID, URL)] = []
        for item in entries where item.isAvailableInRail {
            if item.tabKind == .aiAction {
                nextInfo[item.tabID] = NoteInfo(id: L10n.text("AI 动作耳 · \(item.label)"), summary: "",
                                                color: color(for: item), todoProgress: nil)
                nextItems[item.tabID] = item
                continue
            }
            guard let id = NoteStore.shared.resolveAppearanceIdentity(item.identity) else { continue }
            let color = color(for: item)
            let cached = noteInfo[item.tabID].flatMap { $0.id == id ? $0 : nil }
            nextInfo[item.tabID] = NoteInfo(id: id, summary: cached?.summary ?? "", color: color,
                                            todoProgress: cached?.todoProgress)
            nextItems[item.tabID] = item
            sources.append((item.tabID, NoteStore.shared.url(for: id)))
        }
        byID = nextItems
        noteInfo = nextInfo
        let generation = UUID()
        summaryGeneration = generation
        DispatchQueue.global(qos: .utility).async {
            let loaded = sources.map { ($0.0, Self.noteDetails(at: $0.1)) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.summaryGeneration == generation, !self.emergency,
                      MeetingPrivacyShield.allowsSensitivePresentation else { return }
                for (tabID, details) in loaded {
                    guard let current = self.noteInfo[tabID] else { continue }
                    self.noteInfo[tabID] = NoteInfo(id: current.id, summary: details.summary, color: current.color,
                                                    todoProgress: details.progress)
                    self.ears[.note(tabID)]?.view.setTodoProgress(details.progress)
                }
                self.syncPage()
            }
        }
        retractPageOutsideContext()
        for panel in manager.openIDs.compactMap({ manager.panel(for: $0) }) {
            panel.setHasEdgeTab(panel.noteAppearanceIdentity.flatMap(noteTab(for:)) != nil)
        }
        layout()
    }

    private static func noteDetails(at url: URL) -> (summary: String, progress: TodoProgress?) {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return ("", nil) }
        let head = String(decoding: data.prefix(8_192), as: UTF8.self)
        let text = head.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("![") }
            .prefix(9).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#>*` ")) }
            .joined(separator: "\n")
        let progress = MarkdownTodoCounter.count(in: String(decoding: data, as: UTF8.self))
        return (String(text.prefix(420)), progress)
    }

    private func color(for item: EdgeTabItem) -> NSColor {
        if case .custom(let value) = item.colorToken, let color = Self.color(hex: value) { return color }
        if item.tabKind == .aiAction {
            return item.aiAction?.preset == .translate ? EdgeTabPalette.translation : EdgeTabPalette.action
        }
        let background = NoteStore.shared.appearanceOverrides(for: item.identity)?.background
            ?? Settings.shared.noteAppearanceDefaults.background
        let fallback = EdgeTabPalette.note(for: item.tabID)
        guard background != "none" else { return fallback }
        if let cached = paperColors[background] { return cached ?? fallback }
        let sampled = sampledPaperColor(for: background)
        paperColors.updateValue(sampled, forKey: background)
        return sampled ?? fallback
    }

    private func sampledPaperColor(for background: String) -> NSColor? {
        guard let thumbnail = BackgroundCatalog.thumbnail(for: background),
              let data = thumbnail.tiffRepresentation, let pixels = NSBitmapImageRep(data: data),
              pixels.pixelsWide > 0, pixels.pixelsHigh > 0 else { return nil }
        let grid = 13
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, count: CGFloat = 0
        for row in 0..<grid {
            for column in 0..<grid {
                let x = (2 * column + 1) * pixels.pixelsWide / (2 * grid)
                let y = (2 * row + 1) * pixels.pixelsHigh / (2 * grid)
                guard let pixel = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                red += pixel.redComponent
                green += pixel.greenComponent
                blue += pixel.blueComponent
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return EdgeTabPalette.paperTint(red: red / count, green: green / count, blue: blue / count)
    }

    static func color(hex: String) -> NSColor? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return EdgeTabPalette.sRGB(value)
    }

    static func hex(_ color: NSColor) -> String {
        guard let value = color.usingColorSpace(.sRGB) else { return "#276F65" }
        return String(format: "#%02X%02X%02X", Int((value.redComponent * 255).rounded()),
                      Int((value.greenComponent * 255).rounded()), Int((value.blueComponent * 255).rounded()))
    }

    private func layout(preserveLockedFrame: Bool = false) {
        guard let topology, let preferences, showsEars else {
            columns = []
            hideEars()
            if !showsEars { interaction.dismiss(); syncPage() }
            onIndependentLayout?()
            return
        }
        columns = buildColumns(topology: topology, preferences: preferences, items: rankOrder ?? Array(byID.values))
        MainActor.assumeIsolated { renderEars() }
        if !preserveLockedFrame || shownLock == nil { syncPage() }
        onIndependentLayout?()
    }

    private func buildColumns(topology: Topology, preferences: EdgeTabPreferences, items: [EdgeTabItem]) -> [Column] {
        var anchors = Dictionary(uniqueKeysWithValues: topology.displays.compactMap { display in
            libraryID.flatMap { self.store?.anchor(libraryID: $0, displayKey: display.key) }.map { (display.key, $0) }
        })
        if let rankAnchor { anchors[rankAnchor.displayKey] = rankAnchor }
        return topology.layout(items: items, anchors: anchors, minimal: preferences.compactTabs,
                               showTail: preferences.ballMode == .dockedTail && Settings.shared.showFloatingBall,
                               earStyle: preferences.earStyle, presentation: preferences.earPresentation,
                               activeContextBundleID: activeContextBundleID)
    }

    private func hideEars() {
        stopInteractionTimer()
        stopRailMotion(restore: false)
        railSlots.removeAll()
        hitRailSlots.removeAll()
        updateRailPointerMonitoring()
        for ear in ears.values {
            MainActor.assumeIsolated {
                ear.view.configureDrop()
                ear.view.setTodoProgress(nil)
                ear.view.onRailHover = nil
            }
            ear.surface.orderOut(nil)
        }
        ears.removeAll()
    }

    @MainActor private func renderEars() {
        var live: Set<EarID> = []
        var slots: [RailMotion.Slot] = []
        let style = earStyle
        let compact = usesCompactTabs
        let presentation = earPresentation
        if presentation != motionPresentation || compact != motionCompact || arranging {
            stopRailMotion(restore: true)
            motionPresentation = presentation
            motionCompact = compact
        }
        func rail(_ id: EarID, _ frame: CGRect, _ column: Column, control: Bool = false) -> Ear {
            let pull = presentation.widths(isControl: control).pull
            let maximum = compact ? frame.width : topology?.expandedEarFrame(from: frame, edge: column.edge,
                                                                      displayKey: column.displayKey, width: pull).width ?? frame.width
            let slot = RailMotion.Slot(id: id, restFrame: frame, maximumWidth: maximum, side: column.edge,
                                       displayKey: column.displayKey)
            slots.append(slot)
            let retained = railSlots.contains(slot) ? railFrames[id] : nil
            let ear = surface(id, frame: retained ?? frame)
            ear.view.onRailHover = { [weak self] entered in self?.railHoverChanged(entered) }
            ear.view.paintedEarAt = { [weak self] point in
                guard let self, let slot = self.railUnderPointer(point) else { return nil }
                return self.ears[slot.id]?.view
            }
            ear.view.onDropHover = { [weak self] entered in self?.railDropChanged(id, entered: entered) }
            return ear
        }
        for column in columns {
            for placement in column.tabs {
                let item = placement.item
                guard let info = noteInfo[item.tabID] else { continue }
                let id = EarID.note(item.tabID)
                live.insert(id)
                let ear = rail(id, placement.frame, column)
                let target = Target(tabID: item.tabID, displayKey: column.displayKey)
                let ai = item.tabKind == .aiAction
                let hint = arranging ? L10n.text("拖动排序，按住 Option 移动整列")
                    : ai ? L10n.text("投放素材以预览 AI 动作，单击打开设置")
                         : L10n.text("投放素材以追加到笔记。单击展开，向屏内拉取或撕出。")
                ear.view.render(compact ? "" : item.label, name: info.id, color: info.color,
                                vertical: !presentation.isHorizontal && item.label.count > 1,
                                emphasized: interaction.state.target == target || arranging,
                                hint: hint, side: column.edge, style: style, seed: .init(item.tabID), aiAction: ai,
                                todoProgress: info.todoProgress, presentation: presentation,
                                isAppBound: !item.boundAppBundleIDs.isEmpty, compact: compact)
                ear.view.onPress = { [weak self] in self?.lock(target) }
                if ai, !arranging {
                    ear.view.onDown = nil
                    ear.view.onDrag = nil
                    ear.view.onUp = nil
                } else {
                    ear.view.onDown = { [weak self] point, flags in self?.press(target, edge: column.edge, at: point, flags: flags) }
                    ear.view.onDrag = { [weak self] in self?.drag(to: $0) }
                    ear.view.onUp = { [weak self] in self?.release(at: $0) }
                }
                ear.view.onContext = { [weak self, weak view = ear.view] event in
                    guard let self, let view else { return }
                    if ai { self.showAIActionMenu(item, anchor: view, event: event) }
                    else { self.showTabMenu(item.identity, anchor: view, event: event) }
                }
                if arranging { ear.view.configureDrop() }
                else {
                    ear.view.configureDrop(types: EdgeDropPayload.pasteboardTypes, canReceive: { [weak self] in
                        self?.canStartDrop(target) == true
                    }, receive: { [weak self] pasteboard in
                        self?.performDrop(target, from: pasteboard) == true
                    })
                }
            }
            if let frame = column.overflowFrame {
                let id = EarID.overflow(column.displayKey, column.edge)
                live.insert(id)
                let ear = rail(id, frame, column, control: true)
                ear.view.render("+\(column.overflow.count)", name: L10n.text("更多侧边笔记（\(column.overflow.count)）"),
                                color: EdgeTabPalette.overflow, vertical: false, emphasized: arranging,
                                side: column.edge, style: style, seed: .init(61),
                                presentation: presentation, compact: compact)
                ear.view.onPress = { [weak self, weak view = ear.view] in
                    guard let view else { return }
                    self?.showOverflow(column, anchor: view)
                }
                configureRankHandle(ear.view, column: column)
            }
            if let frame = column.tailFrame {
                let id = EarID.launcher(column.displayKey, column.edge)
                live.insert(id)
                let ear = rail(id, frame, column, control: true)
                ear.view.renderLauncher(side: column.edge, style: style, presentation: presentation,
                                        compact: compact, emphasized: arranging)
                ear.view.onPress = { [weak self, weak view = ear.view] in
                    guard let view else { return }
                    self?.onLauncher?(view)
                }
                ear.view.onContext = { [weak self, weak view = ear.view] _ in
                    guard let view else { return }
                    self?.onLauncher?(view)
                }
                configureRankHandle(ear.view, column: column)
            }
        }
        for key in Set(ears.keys).subtracting(live) {
            // The original mouse-down window must survive until its drag has ended.
            if case .note(let id) = key, owner?.tabID == id { continue }
            if let ear = ears.removeValue(forKey: key) {
                ear.view.configureDrop()
                ear.view.setTodoProgress(nil)
                ear.view.onRailHover = nil
                ear.surface.orderOut(nil)
            }
        }
        if railSlots != slots {
            railSlots = slots
            stopRailMotion(restore: true)
            updateRailStack(raising: nil, force: true)
        }
        updateRailPointerMonitoring()
    }

    private func canStartDrop(_ target: Target) -> Bool {
        showsEars && !arranging && menuTracking == 0 && !nativeResize && move == nil && owner == nil &&
            !NoteWindowManager.shared.isTrackingWindowGeometry && admits(target)
    }

    @MainActor private func performDrop(_ target: Target, from pasteboard: NSPasteboard) -> Bool {
        guard canStartDrop(target), let entry = byID[target.tabID],
              let privacy = MeetingPrivacyShield.presentationGeneration else { return false }
        let scope = dropLibraryGeneration
        let permitted: @MainActor () -> Bool = { [weak self] in
            guard let self, MeetingPrivacyShield.presentationGeneration == privacy,
                  self.dropLibraryGeneration == scope, self.libraryID == entry.libraryID, self.showsEars,
                  let current = self.item(for: entry.identity), current.tabID == entry.tabID,
                  current.tabKind == entry.tabKind, current.aiAction == entry.aiAction else { return false }
            return self.appContext.admits(current)
        }
        do {
            let capture = try EdgeDropPayload.capture(from: pasteboard)
            let note = entry.tabKind == .note ? try EdgeDropWriteback.prepare(entry.identity) : nil
            Task { @MainActor in
                let result = await Task.detached(priority: .userInitiated) { Result { try capture.decode() } }.value
                guard permitted(), !arranging else { return }
                switch result {
                case .success(let payload):
                    if let note { EdgeDropWriteback.append(payload, to: note, permitted: permitted) }
                    else if let config = entry.aiAction {
                        EdgeDropAI.present(payload, config: config, library: entry.libraryID, permitted: permitted)
                    }
                case .failure(let error):
                    CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange)
                }
            }
            return true
        } catch {
            CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange)
            return false
        }
    }

    private func configureRankHandle(_ view: EdgeEarView, column: Column) {
        if arranging {
            view.onDown = { [weak self] point, _ in self?.beginRank(display: column.displayKey, edge: column.edge, tabID: nil, point: point) }
            view.onDrag = { [weak self] in self?.drag(to: $0) }
            view.onUp = { [weak self] in self?.release(at: $0) }
        } else {
            view.onDown = nil
            view.onDrag = nil
            view.onUp = nil
        }
    }

    @MainActor private func surface(_ id: EarID, frame: CGRect) -> Ear {
        if let ear = ears[id] {
            ear.surface.sharingType = Settings.shared.windowSharingType
            if ear.surface.frame != frame { ear.surface.setFrame(frame, display: true) }
            return ear
        }
        let window = EdgeEarSurface(frame: frame)
        let view = EdgeEarView(frame: NSRect(origin: .zero, size: frame.size))
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.sharingType = Settings.shared.windowSharingType
        window.setFrame(frame, display: false)
        let ear = Ear(surface: window, view: view)
        ears[id] = ear
        window.orderFrontRegardless()
        return ear
    }

    @MainActor private func updateRailStack(raising raised: EarID?, force: Bool = false) {
        let previous = raisedRailID
        guard force || raised != previous else { return }
        raisedRailID = raised
        hitRailSlots = railSlots
        if let index = hitRailSlots.firstIndex(where: { $0.id == raised }) {
            let slot = hitRailSlots.remove(at: index)
            hitRailSlots.insert(slot, at: 0)
        }
        for column in columns {
            let stack = hitRailSlots.filter { $0.side == column.edge && $0.displayKey == column.displayKey }
            guard stack.count > 1, force || stack.contains(where: { $0.id == previous || $0.id == raised }) else { continue }
            EdgeEarSurface.orderStack(frontToBack: stack.compactMap { ears[$0.id]?.surface })
        }
    }

    @MainActor private func railUnderPointer(_ point: CGPoint) -> RailMotion.Slot? {
        for slot in hitRailSlots {
            guard let ear = ears[slot.id], ear.surface.isVisible, ear.surface.frame.contains(point) else { continue }
            let local = ear.view.convert(ear.surface.convertPoint(fromScreen: point), from: nil)
            if ear.view.containsDropPoint(local) { return slot }
        }
        return nil
    }

    @MainActor private func railDropChanged(_ id: EarID, entered: Bool) {
        if entered {
            dropRailID = id
            if canMoveRail { updateRailStack(raising: id) }
        } else if dropRailID == id { dropRailID = nil }
        requestRailFrame()
    }

    private var canMoveRail: Bool {
        showsEars && !usesCompactTabs && !arranging && menuTracking == 0 && !nativeResize && move == nil &&
            owner == nil && !NoteWindowManager.shared.isTrackingWindowGeometry && !railSlots.isEmpty
    }

    private func updateRailPointerMonitoring() {
        let monitors = canMoveRail && earPresentation == .horizontalWave && !reduceMotion
        if !monitors {
            if let monitor = railGlobalPointer { NSEvent.removeMonitor(monitor); railGlobalPointer = nil }
            if let monitor = railLocalPointer { NSEvent.removeMonitor(monitor); railLocalPointer = nil }
            return
        }
        if railGlobalPointer == nil {
            railGlobalPointer = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                self?.railPointerMoved()
            }
        }
        if railLocalPointer == nil {
            railLocalPointer = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.railPointerMoved()
                return event
            }
        }
    }

    private func railPointerMoved() {
        requestRailFrame()
        updateWaveHover(at: NSEvent.mouseLocation)
    }

    private func updateWaveHover(at point: CGPoint) {
        guard canMoveRail, earPresentation == .horizontalWave, !reduceMotion, !interaction.clickOnly else { return }
        let current = target(at: point)
        guard current != observedWaveTarget else { return }
        observedWaveTarget = current
        wakeInteraction()
    }

    private func railHoverChanged(_ entered: Bool) {
        if !showsEars || arranging { return }
        if entered && canMoveRail {
            MainActor.assumeIsolated {
                if let hit = railUnderPointer(NSEvent.mouseLocation) { updateRailStack(raising: hit.id) }
            }
        }
        requestRailFrame()
        if entered || shownPeek != nil || tickTimer != nil { wakeInteraction() }
    }

    private func requestRailFrame() {
        updateRailPointerMonitoring()
        guard canMoveRail, railDisplayLink == nil else { return }
        let point = NSEvent.mouseLocation
        let needsFrames = applyRailMotion(at: point, delta: 0)
        guard needsFrames, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let link = screen.displayLink(target: self, selector: #selector(advanceRailFrame(_:)))
        railLastFrameTime = nil
        railDisplayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advanceRailFrame(_ link: CADisplayLink) {
        guard railDisplayLink === link else { return }
        guard canMoveRail else { pauseRailFrames(); return }
        let delta = railLastFrameTime.map { link.timestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
        railLastFrameTime = link.timestamp
        let point = NSEvent.mouseLocation
        let needsFrames = applyRailMotion(at: point, delta: delta)
        // Growing the window below a stationary pointer doesn't always deliver
        // mouseEntered in AppKit. Use the same painted contour during the wave.
        updateWaveHover(at: point)
        if !needsFrames { pauseRailFrames() }
    }

    private func pauseRailFrames() {
        railDisplayLink?.invalidate()
        railDisplayLink = nil
        railLastFrameTime = nil
    }

    private func stopRailMotion(restore: Bool) {
        pauseRailFrames()
        railMotion.reset()
        railFrames.removeAll(keepingCapacity: true)
        observedWaveTarget = nil
        dropRailID = nil
        MainActor.assumeIsolated {
            updateRailStack(raising: nil)
            for slot in railSlots {
                guard let ear = ears[slot.id] else { continue }
                if restore && ear.surface.frame != slot.restFrame { ear.surface.setFrame(slot.restFrame, display: true) }
                ear.view.setPresentationMotion(0)
            }
        }
    }

    private func applyRailMotion(at point: CGPoint, delta: TimeInterval) -> Bool {
        MainActor.assumeIsolated {
            let hovered = railUnderPointer(point)
            let peeked = interaction.state.peekingTarget.map { EarID.note($0.tabID) }
            let presentation = earPresentation
            let update = railMotion.step(presentation: presentation, slots: railSlots, pointer: point,
                                         pointerDisplayKey: hovered?.displayKey ?? topology?.display(at: point)?.key,
                                         hovered: dropRailID ?? hovered?.id, peeked: peeked, compact: usesCompactTabs,
                                         reduceMotion: reduceMotion, delta: delta,
                                         time: ProcessInfo.processInfo.systemUptime)
            updateRailStack(raising: update.raised)
            var peekMoved = false
            for slot in railSlots {
                guard let sample = update.samples[slot.id], let ear = ears[slot.id] else { continue }
                var frame = slot.restFrame
                frame.size.width = sample.frame.width.rounded()
                if slot.side == .right { frame.origin.x = slot.restFrame.maxX - frame.width }
                if ear.surface.frame != frame {
                    ear.surface.setFrame(frame, display: true)
                    if slot.id == peeked { peekMoved = true }
                }
                railFrames[slot.id] = ear.surface.frame
                ear.view.setPresentationMotion(sample.fraction, breath: sample.breath ?? 0)
            }
            if peekMoved, let target = shownPeek { showPeek(target, positionOnly: true) }
            return update.needsFrames
        }
    }

    private func target(at point: CGPoint) -> Target? {
        MainActor.assumeIsolated {
            guard let slot = railUnderPointer(point), case .note(let id) = slot.id,
                  byID[id]?.tabKind == .note else { return nil }
            return Target(tabID: id, displayKey: slot.displayKey)
        }
    }

    private func resetEntry() {
        let current = target(at: NSEvent.mouseLocation)
        observedWaveTarget = current
        interaction.resetPointerEntry(over: current)
        updateRailPointerMonitoring()
        if refreshRequested { wakeInteraction() }
    }

    private func wakeInteraction() {
        guard tickTimer == nil else { return }
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopInteractionTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func tick() {
        let point = NSEvent.mouseLocation
        if let move, let panel = move.panel {
            trackWindowMove(panel, gesture: move.id, pointer: point)
            return
        }
        guard showsEars, menuTracking == 0, !nativeResize, !NoteWindowManager.shared.isTrackingWindowGeometry else {
            stopInteractionTimer()
            return
        }
        if owner != nil || rank != nil {
            if NSEvent.pressedMouseButtons & 1 != 0 { ownerSawRelease = false }
            else if ownerSawRelease {
                owner = nil
                pendingTear = nil
                ownerSawRelease = false
                cancelRank()
                if case .locked(let target) = interaction.state {
                    interaction.dismiss()
                    interaction.lock(target)
                } else { interaction.dismiss() }
                syncPage()
                resetEntry()
                requestRailFrame()
            } else { ownerSawRelease = true }
            return
        }
        if refreshRequested { refresh() }
        guard !arranging else { stopInteractionTimer(); return }
        let before = interaction.state
        // A tooltip or menu tracking session must not open another panel.
        let inside = peekGeometryContains(point)
        let target = target(at: point)
        interaction.pointer(over: target, insidePeek: inside, now: ProcessInfo.processInfo.systemUptime,
                            buttonsDown: NSEvent.pressedMouseButtons != 0)
        if before != interaction.state { syncPage() }
        if !interaction.hasPendingHover,
           interaction.state.peekingTarget == nil || interaction.state.peekingTarget == target {
            stopInteractionTimer()
        }
    }

    private func peekGeometryContains(_ point: CGPoint) -> Bool {
        if preview?.frame.contains(point) == true || previewControl?.surface.frame.contains(point) == true { return true }
        guard let display = shownPeek?.displayKey else { return false }
        return columns.contains { $0.displayKey == display && $0.frame.contains(point) } ||
            railSlots.contains { $0.displayKey == display && railFrames[$0.id]?.contains(point) == true }
    }

    private func press(_ target: Target, edge: EdgeTabSide, at point: CGPoint, flags: NSEvent.ModifierFlags) {
        guard showsEars, admits(target) else { return }
        if arranging {
            let tabID = flags.contains(.option) ? nil : target.tabID
            beginRank(display: target.displayKey, edge: edge, tabID: tabID, point: point)
            return
        }
        if interaction.press(target, at: point, side: edge.gestureSide) {
            owner = target
            pauseRailFrames()
            updateRailPointerMonitoring()
            wakeInteraction()
            pendingTear = nil
            ownerSawRelease = false
        }
    }

    private func drag(to point: CGPoint) {
        if rank != nil { updateRank(point); return }
        guard owner != nil, pendingTear == nil else { return }
        if case .tearOut(let target) = interaction.drag(to: point) {
            // The reducer latches intent at the threshold. Opening and saving a
            // free window belongs to mouse-up, outside the held input interval.
            pendingTear = target
            return
        }
        syncPage()
    }

    private func release(at point: CGPoint) {
        if rank != nil { finishRank(point); return }
        guard owner != nil else { return }
        owner = nil
        if let target = pendingTear {
            pendingTear = nil
            tearOut(target, at: point)
        } else if case .tearOut(let target) = interaction.release(at: point) {
            tearOut(target, at: point)
        }
        if refreshRequested { refresh() }
        syncPage()
        MainActor.assumeIsolated { renderEars() }
        requestRailFrame()
    }

    func lock(_ target: Target) {
        guard !arranging, showsEars, admits(target), !NoteWindowManager.shared.isTrackingWindowGeometry else { return }
        if let item = byID[target.tabID], item.tabKind == .aiAction {
            MainActor.assumeIsolated { configureAIAction(item, anchor: ears[.note(item.tabID)]?.view) }
            return
        }
        lastDisplayKey = target.displayKey
        interaction.lock(target)
        syncPage()
    }

    func shortcut() {
        guard isStarted, showsEars, !arranging, !NoteWindowManager.shared.isTrackingWindowGeometry, let topology else { return }
        let key = topology.display(at: NSEvent.mouseLocation)?.key
            ?? lastDisplayKey.flatMap { k in topology.displays.first { $0.key == k }?.key }
            ?? topology.main?.key
        let placed = columns.filter { $0.displayKey == key }
        guard let key else { return }
        let online = Set(topology.displays.map(\.key))
        let parked = byID.values.filter {
            $0.tabKind == .note && appContext.admits($0) && ($0.displayKey == key || (key == topology.main?.key && !online.contains($0.displayKey)))
        }
        guard let item = placed.lazy.flatMap(\.tabs).first(where: { $0.item.tabKind == .note })?.item
                  ?? placed.lazy.flatMap(\.overflow).first(where: { $0.tabKind == .note })
                  ?? parked.min(by: Self.order) else { return }
        lastDisplayKey = key
        interaction.toggleFromShortcut(Target(tabID: item.tabID, displayKey: key))
        syncPage()
    }

    func reattach(_ panel: NotePanel) -> Bool {
        guard let identity = panel.noteAppearanceIdentity, noteTab(for: identity) != nil, showsEars else { return false }
        park(panel)
        return true
    }

    func dismissSidePage() {
        guard isStarted else { return }
        interaction.dismiss()
        syncPage()
        resetEntry()
    }

    func closeSidePage(_ panel: NotePanel) -> Bool {
        guard lockedPanel === panel else { return false }
        interaction.dismiss()
        syncPage()
        return true
    }

    private func syncPage() {
        let previousPeek = shownPeek
        switch interaction.state {
        case .resting:
            hidePeek()
            parkLocked()
        case .peeking(let target):
            parkLocked()
            MainActor.assumeIsolated { showPeek(target) }
            if owner == nil { wakeInteraction() }
        case .locked(let target):
            hidePeek()
            if shownLock != target { parkLocked() }
            showLocked(target)
        }
        if previousPeek != shownPeek { requestRailFrame() }
    }

    private func placement(_ target: Target, live: Bool = false) -> (CGRect, EdgeTabSide)? {
        guard admits(target) else { return nil }
        let onscreen = columns.filter { $0.displayKey == target.displayKey }
        for column in onscreen {
            if let frame = column.tabs.first(where: { $0.item.tabID == target.tabID })?.frame {
                return ((live ? railFrames[.note(target.tabID)] : nil) ?? frame, column.edge)
            }
            if column.overflow.contains(where: { $0.tabID == target.tabID }), let frame = column.overflowFrame {
                return ((live ? railFrames[.overflow(column.displayKey, column.edge)] : nil) ?? frame, column.edge)
            }
        }
        // Explicit invocation remains available when all ears for this display have to yield.
        guard let item = byID[target.tabID], let topology,
              let display = topology.displays.first(where: { $0.key == target.displayKey }) else {
            return nil
        }
        let safe = display.safeFrame
        let width = EdgeTabLayout.earWidth(for: earPresentation, minimal: usesCompactTabs)
        let height = earPresentation.isHorizontal && !usesCompactTabs ? earPresentation.height : 48
        let row = (safe.midY - height / 2)...(safe.midY + height / 2)
        let x = topology.railX(on: display, edge: item.preferredEdge, width: width, row: row)
        return (CGRect(x: x, y: row.lowerBound, width: width, height: height), item.preferredEdge)
    }

    @MainActor private func showPeek(_ target: Target, positionOnly: Bool = false) {
        guard let info = noteInfo[target.tabID], let (ear, side) = placement(target, live: true),
              let frame = topology?.pageFrame(near: ear, edge: side, displayKey: target.displayKey,
                                              width: 280, height: 225, earStyle: earStyle, minimal: usesCompactTabs,
                                              presentation: earPresentation, peek: true) else {
            hidePeek()
            return
        }
        let pulling = interaction.isPulling
        var reveal = frame
        if pulling {
            reveal.size.width = min(frame.width, 76 + interaction.pullDistance * 2.55)
            if side == .right { reveal.origin.x = frame.maxX - reveal.width }
        }
        let contentKey = "\(side.rawValue)\n\(info.id)\n\(info.summary)\(Self.hex(info.color))"
        if shownPeek != target || shownPeekInfo != contentKey {
            hidePeek()
            let panel = EdgePreviewSurface(frame: reveal, castsShadow: true)
            panel.title = L10n.text("窥视 · \(info.id)")
            panel.sharingType = Settings.shared.windowSharingType
            panel.contentView = EdgeSummaryView(frame: CGRect(origin: .zero, size: reveal.size),
                                                title: info.id,
                                                summary: info.summary.isEmpty ? L10n.text("没有可预览的正文") : info.summary,
                                                accent: info.color, side: side, style: earStyle,
                                                todoProgress: info.todoProgress)
            if !reduceMotion, !pulling { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            if panel.alphaValue == 0 {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    panel.animator().alphaValue = 1
                }
            }
            preview = panel
            shownPeek = target
            shownPeekInfo = contentKey
        } else {
            if preview?.frame != reveal { preview?.setFrame(reveal, display: true) }
            if !positionOnly, let card = preview?.contentView as? EdgeSummaryView {
                card.style = earStyle
                card.todoProgress = info.todoProgress
            }
        }
        if pulling {
            previewControl?.surface.orderOut(nil)
            previewControl = nil
            return
        }
        let buttonFrame = CGRect(x: frame.midX - 34, y: frame.minY + 12, width: 68, height: 24)
        let label = L10n.text("固定展开")
        let name = L10n.text("固定展开 \(info.id)")
        if let previewControl {
            if previewControl.surface.frame != buttonFrame { previewControl.surface.setFrame(buttonFrame, display: true) }
            if !positionOnly {
                previewControl.view.render(label, name: name, color: info.color, vertical: false, style: earStyle)
            }
            return
        }
        let button = EdgeEarSurface(frame: buttonFrame)
        button.sharingType = Settings.shared.windowSharingType
        let view = EdgeEarView(frame: CGRect(origin: .zero, size: buttonFrame.size))
        view.render(label, name: name, color: info.color, vertical: false, style: earStyle)
        view.onPress = { [weak self] in self?.lock(target) }
        button.contentView = view
        button.orderFrontRegardless()
        previewControl = Ear(surface: button, view: view)
    }

    private func hidePeek() {
        MainActor.assumeIsolated { (preview?.contentView as? EdgeSummaryView)?.todoProgress = nil }
        preview?.orderOut(nil)
        previewControl?.surface.orderOut(nil)
        preview = nil
        previewControl = nil
        shownPeek = nil
        shownPeekInfo = nil
    }

    private func showLocked(_ target: Target) {
        guard let item = byID[target.tabID], let info = noteInfo[target.tabID],
              let (ear, side) = placement(target),
              let frame = topology?.pageFrame(near: ear, edge: side, displayKey: target.displayKey,
                                              width: 340, height: 465, earStyle: earStyle, minimal: usesCompactTabs,
                                              presentation: earPresentation) else {
            interaction.dismiss()
            parkLocked()
            return
        }
        if let panel = lockedPanel, shownLock == target {
            if !NoteWindowManager.shared.isTrackingWindowGeometry(for: panel),
               !panel.inLiveResize, panel.frame != frame { panel.setFrame(frame, display: true) }
            return
        }
        guard !pendingClose.contains(item.identity) else { return }
        guard let panel = NoteWindowManager.shared.openEdgePage(info.id, identity: item.identity, frame: frame) else {
            interaction.dismiss()
            return
        }
        lockedPanel = panel
        shownLock = target
        lastDisplayKey = target.displayKey
    }

    private func parkLocked() {
        guard let panel = lockedPanel else { shownLock = nil; return }
        lockedPanel = nil
        shownLock = nil
        park(panel)
    }

    private func park(_ panel: NotePanel) {
        panel.orderOut(nil)
        guard let identity = panel.noteAppearanceIdentity else { return }
        pendingClose.insert(identity)
        NoteWindowManager.shared.closeAfterSaving(panel.noteID) { [weak self] saved in
            guard let self else { return }
            self.pendingClose.remove(identity)
            if !saved, self.showsEars {
                CaptureToast.shared.show(L10n.text("侧页已收起，未保存草稿仍保留在编辑器中"), accent: .systemOrange)
            }
            if self.showsEars { self.syncPage() }
        }
    }

    func detach(_ identity: NoteAppearanceIdentity) {
        guard let item = noteTab(for: identity) else { return }
        let display = columns.first { $0.tabs.contains { $0.item.tabID == item.tabID }
            || $0.overflow.contains { $0.tabID == item.tabID } }?.displayKey
            ?? topology?.display(at: NSEvent.mouseLocation)?.key ?? topology?.main?.key ?? item.displayKey
        tearOut(Target(tabID: item.tabID, displayKey: display), at: NSEvent.mouseLocation)
    }

    private func tearOut(_ target: Target, at pointer: CGPoint) {
        let manager = NoteWindowManager.shared
        guard admits(target), let item = byID[target.tabID], let id = NoteStore.shared.resolveAppearanceIdentity(item.identity),
              !pendingClose.contains(item.identity),
              manager.panel(for: id) == nil || manager.panel(for: id)?.noteAppearanceIdentity == item.identity else { return }
        if shownLock?.tabID == target.tabID, let panel = lockedPanel {
            lockedPanel = nil
            shownLock = nil
            interaction.dismiss()
            panel.setEdgePage(false)
            NoteWindowManager.shared.recordFreeWindow(panel, near: pointer)
        } else {
            if case .peeking = interaction.state { interaction.dismiss() }
            if let panel = manager.open(id, focus: false, createIfMissing: false) {
                panel.setEdgePage(false)
                NoteWindowManager.shared.recordFreeWindow(panel, near: pointer)
            }
        }
        syncPage()
    }

    func trackWindowMove(_ panel: NotePanel, gesture: UUID, pointer: CGPoint) {
        guard showsEars, !arranging, !panel.isInEdgePage, let topology else { return }
        if move?.id != gesture {
            if case .peeking = interaction.state { interaction.dismiss(); syncPage() }
            move = Move(id: gesture, panel: panel)
            pauseRailFrames()
            updateRailPointerMonitoring()
            wakeInteraction()
        }
        guard var current = move else { return }
        let candidate = topology.attachmentCandidate(pointer: pointer, frame: panel.frame,
                                                     earStyle: earStyle, minimal: usesCompactTabs,
                                                     presentation: earPresentation)
        current.candidate = candidate
        let token = candidate.map { EdgeFlickDwell.Candidate(displayKey: $0.displayKey, side: $0.edge.gestureSide) }
        let ready = current.dwell.update(candidate: token, now: ProcessInfo.processInfo.systemUptime, pointer: pointer)
        move = current
        if ready != nil, let candidate, let frame = projectedTabFrame(panel, to: candidate) {
            showGhost(frame)
        } else { hideGhost() }
    }

    func endWindowMove(_ panel: NotePanel, gesture: UUID, startFrame: CGRect, pointer: CGPoint) -> MoveEnd {
        defer { cancelWindowMove() }
        if panel.isInEdgePage {
            guard let target = shownLock, let (_, side) = placement(target) else { return .restoreSidePage }
            let delta = panel.frame.minX - startFrame.minX
            let inward = side == .left ? delta : -delta
            return inward >= 160 && showsEars ? .detachSidePage : .restoreSidePage
        }
        guard var current = move, current.id == gesture,
              let candidate = topology?.attachmentCandidate(pointer: pointer, frame: panel.frame,
                                                     earStyle: earStyle, minimal: usesCompactTabs,
                                                     presentation: earPresentation),
              candidate.persistable, projectedTabFrame(panel, to: candidate) != nil else { return .ordinary }
        let token = EdgeFlickDwell.Candidate(displayKey: candidate.displayKey, side: candidate.edge.gestureSide)
        if current.dwell.finish(candidate: token, now: ProcessInfo.processInfo.systemUptime, pointer: pointer) != nil {
            return .attach(candidate)
        }
        return .ordinary
    }

    private func attachmentItem(_ panel: NotePanel, to attachment: Attachment) -> EdgeTabItem? {
        guard let identity = panel.noteAppearanceIdentity, store != nil else { return nil }
        let old = noteTab(for: identity)
        var item = old ?? EdgeTabItem(libraryID: identity.libraryID, noteID: identity.noteID,
                         label: EdgeTabItem.defaultLabel(for: panel.noteID), displayKey: attachment.displayKey)
        if old == nil || item.displayKey != attachment.displayKey || item.preferredEdge != attachment.edge {
            item.orderIndex = nextOrder(on: attachment.displayKey, edge: attachment.edge)
        }
        item.displayKey = attachment.displayKey
        item.preferredEdge = attachment.edge
        return item
    }

    private func projectedTabFrame(_ panel: NotePanel, to attachment: Attachment) -> CGRect? {
        guard let topology, let preferences, let item = attachmentItem(panel, to: attachment) else { return nil }
        let staged = byID.values.filter { $0.identity != item.identity } + [item]
        for column in buildColumns(topology: topology, preferences: preferences, items: staged)
            where column.displayKey == attachment.displayKey {
            if let tab = column.tabs.first(where: { $0.item.tabID == item.tabID }) { return tab.frame }
            if column.overflow.contains(where: { $0.tabID == item.tabID }) { return column.overflowFrame }
        }
        return nil
    }

    func commitWindowAttachment(_ panel: NotePanel, to attachment: Attachment) -> Bool {
        guard let identity = panel.noteAppearanceIdentity, let store, showsEars,
              NoteStore.shared.resolveAppearanceIdentity(identity) == panel.noteID,
              let item = attachmentItem(panel, to: attachment) else { return false }
        guard change({ try store.upsert(item) }) else { return false }
        if lockedPanel === panel {
            lockedPanel = nil
            shownLock = nil
            interaction.dismiss()
        }
        park(panel)
        syncPage()
        return true
    }

    func finishSidePageDetach(_ panel: NotePanel) {
        if lockedPanel === panel {
            lockedPanel = nil
            shownLock = nil
            interaction.dismiss()
        }
        panel.setEdgePage(false)
        syncPage()
    }

    func cancelWindowMove() {
        let wasMoving = move != nil
        move = nil
        hideGhost()
        resetEntry()
        if wasMoving { requestRailFrame() }
    }

    private func showGhost(_ frame: CGRect) {
        if let ghost {
            if ghost.frame != frame { ghost.setFrame(frame, display: true) }
            return
        }
        let window = EdgePreviewSurface(frame: frame)
        window.sharingType = Settings.shared.windowSharingType
        let view = EdgeGhostView(frame: CGRect(origin: .zero, size: frame.size))
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.orderFrontRegardless()
        ghost = window
    }

    private func hideGhost() { ghost?.orderOut(nil); ghost = nil }

    func refreshLauncherLayout() { layout() }

    func setNativeResize(_ active: Bool) {
        nativeResize = active
        if active { pauseRailFrames(); updateRailPointerMonitoring() }
        if active, case .peeking = interaction.state { interaction.dismiss(); syncPage() }
        if !active { resetEntry(); requestRailFrame() }
    }

    func withMenuTracking(_ action: () -> Void) {
        menuTracking += 1
        pauseRailFrames()
        updateRailPointerMonitoring()
        defer { menuTracking -= 1; resetEntry(); requestRailFrame() }
        action()
    }

    func independentBallFrame(_ frame: CGRect) -> CGRect? {
        guard showsEars else { return nil }
        return topology?.avoid(ball: frame, for: columns)
    }

    func setArranging(_ enabled: Bool) {
        guard showsEars, arranging != enabled else { return }
        if !enabled { cancelRank(exitMode: true); return }
        arranging = true
        interaction.setSuppression(.rearranging, enabled: true)
        syncPage()
        NoteWindowManager.shared.cancelFrameInteraction()
        layout()
        if let screen = topology?.display(at: NSEvent.mouseLocation) ?? topology?.main {
            let safe = screen.safeFrame
            guard safe.width >= 184, safe.height >= 56 else { cancelRank(exitMode: true); return }
            let frame = CGRect(x: safe.midX - 86, y: safe.maxY - 56, width: 172, height: 28)
            let panel = EdgeRankSurface(frame: frame)
            panel.level = .floating
            panel.sharingType = Settings.shared.windowSharingType
            let view = EdgeEarView(frame: CGRect(origin: .zero, size: frame.size))
            view.render(L10n.text("完成排位   ·   Esc 取消"), name: L10n.text("完成排位"), color: .systemTeal,
                        vertical: false, hint: L10n.text("按住 Option 拖动整列"), style: earStyle)
            view.onPress = { [weak self] in self?.setArranging(false) }
            panel.contentView = view
            panel.makeKeyAndOrderFront(nil)
            rankControl = panel
        }
    }

    func cancelArrangementFromKey(in window: NSWindow?) -> Bool {
        guard arranging, let rankControl, window === rankControl, rankControl.isKeyWindow else { return false }
        cancelRank(exitMode: true)
        return true
    }

    private func beginRank(display key: String, edge: EdgeTabSide, tabID: UUID?, point: CGPoint) {
        guard arranging, let store, let libraryID,
              topology?.displays.contains(where: { $0.key == key && $0.persistable }) == true,
              let column = columns.first(where: { $0.displayKey == key && $0.edge == edge }),
              column.overflow.count + column.tabs.count > 0 || tabID == nil else { return }
        let anchor = store.anchor(libraryID: libraryID, displayKey: key)
            ?? DisplayAnchor(libraryID: libraryID, displayKey: key, preferredEdge: edge)
        let ranking = Array(byID.values)
        rank = Rank(anchor: anchor, column: column, items: ranking,
                    drag: EdgeRankDrag(displayKey: key, operation: tabID.map { .item($0) } ?? .column(edge.gestureSide), origin: point))
        ownerSawRelease = false
        wakeInteraction()
    }

    private func updateRank(_ point: CGPoint) {
        guard let current = rank else { return }
        if let intent = current.drag.update(to: point) { stageRank(intent, from: current) }
    }

    private func stageRank(_ intent: EdgeRankDrag.Intent, from current: Rank) {
        switch intent.operation {
        case .column(let edge):
            var next = current.anchor
            next.normalizedY = topology?.normalizedY(at: current.column.frame.maxY + intent.verticalDelta,
                                                    displayKey: intent.displayKey) ?? current.anchor.normalizedY
            next.preferredEdge = edge == .left ? .left : .right
            rankAnchor = next
        case .item(let id):
            guard let placement = current.column.tabs.first(where: { $0.item.tabID == id }) else { return }
            let row = placement.frame.height + EdgeTabLayout.rowSpacing(minimal: usesCompactTabs, presentation: earPresentation)
            let changes = appContext.moved(id, by: Int((-intent.verticalDelta / row).rounded()), among: current.items)
            let affected = Dictionary(uniqueKeysWithValues: changes.map { ($0.tabID, $0) })
            rankOrder = current.items.map { affected[$0.tabID] ?? $0 }
        }
        layout()
    }

    private func finishRank(_ point: CGPoint) {
        guard var current = rank, let store else { return }
        if let intent = current.drag.finish(at: point) {
            stageRank(intent, from: current)
            let original = Dictionary(uniqueKeysWithValues: current.items.map { ($0.tabID, $0) })
            let changed = (rankOrder ?? []).filter { original[$0.tabID] != $0 }
            let anchor = rankAnchor
            cancelRank()
            change { try store.updatePlacement(anchor: anchor, items: changed) }
        } else {
            cancelRank()
        }
    }

    private func cancelRank(exitMode: Bool = false, relayout: Bool = true) {
        rank = nil
        rankOrder = nil
        rankAnchor = nil
        if exitMode, arranging {
            arranging = false
            rankControl?.orderOut(nil)
            rankControl = nil
            interaction.setSuppression(.rearranging, enabled: false)
            resetEntry()
        }
        if relayout { layout() }
    }

    func toggleClickOnly() {
        guard var value = preferences else { return }
        value.triggerMode = value.triggerMode == .clickOnly ? .hoverAndClick : .clickOnly
        savePreferences(value)
    }

    func toggleCompact() {
        guard var value = preferences else { return }
        value.compactTabs.toggle()
        savePreferences(value)
    }

    func togglePauseCurrentApp() {
        guard var value = preferences, let app = activeContextBundleID else { return }
        if isPausedHere {
            value.pausedBundleIDs = value.pausedBundleIDs.filter { EdgeTabItem.canonicalAppBundleID($0) != app }
        } else {
            value.pausedBundleIDs.insert(app)
        }
        savePreferences(value)
    }

    @MainActor func makeAppearancePicker() -> EdgeAppearancePicker {
        let picker = EdgeAppearancePicker(presentation: earPresentation, style: earStyle) { [weak self] presentation, style in
            self?.setEarAppearance(presentation: presentation, style: style) ?? false
        }
        appearancePickers.add(picker)
        return picker
    }

    @MainActor @discardableResult
    func setEarAppearance(presentation: EdgeEarPresentation, style: EdgeEarStyle) -> Bool {
        guard MeetingPrivacyShield.allowsSensitivePresentation, move == nil, rank == nil, owner == nil,
              !nativeResize, !NoteWindowManager.shared.isTrackingWindowGeometry,
              let store, var value = preferences else { return false }
        let changesPresentation = value.earPresentation != presentation
        guard !changesPresentation || (!transitioningLibrary && !arranging) else { return false }
        value.earPresentation = presentation
        value.earStyle = style
        do {
            if try store.setPreferences(value) {
                if changesPresentation { stopRailMotion(restore: true) }
                layout(preserveLockedFrame: true)
                if changesPresentation { resetEntry() }
                for picker in appearancePickers.allObjects {
                    picker.setSelection(presentation: presentation, style: style)
                }
            }
            return true
        } catch {
            showStoreError(error)
            return false
        }
    }

    @MainActor @discardableResult
    func setEarStyle(_ style: EdgeEarStyle) -> Bool {
        setEarAppearance(presentation: earPresentation, style: style)
    }

    @MainActor @discardableResult
    func setEarPresentation(_ presentation: EdgeEarPresentation) -> Bool {
        setEarAppearance(presentation: presentation, style: earStyle)
    }

    func setBallMode(_ mode: EdgeFloatingBallMode) {
        guard move == nil, rank == nil, owner == nil, !nativeResize,
              !NoteWindowManager.shared.isTrackingWindowGeometry, var value = preferences else { return }
        value.ballMode = mode
        if mode != .hidden { value.lastVisibleBallMode = mode }
        if savePreferences(value), Settings.shared.showFloatingBall != (mode != .hidden) {
            Settings.shared.showFloatingBall = mode != .hidden
        }
    }

    func updateLauncherPreferenceFromLegacyControl() {
        guard let value = preferences, (value.ballMode != .hidden) != Settings.shared.showFloatingBall else { return }
        setBallMode(Settings.shared.showFloatingBall ? value.lastVisibleBallMode : .hidden)
    }

    func toggleLauncher() -> Bool {
        guard let value = preferences else { return false }
        setBallMode(value.ballMode == .hidden ? value.lastVisibleBallMode : .hidden)
        return true
    }

    @discardableResult
    private func savePreferences(_ value: EdgeTabPreferences) -> Bool {
        guard let store else { return false }
        return change {
            let changed = try store.setPreferences(value)
            interaction.clickOnly = value.triggerMode == .clickOnly
            return changed
        }
    }

    @discardableResult
    func change(_ operation: () throws -> Bool) -> Bool {
        do {
            if try operation() { refresh() }
            return true
        } catch {
            showStoreError(error)
            return false
        }
    }

    private func showStoreError(_ error: Error) {
        let message: String
        switch error as? EdgeTabStore.StoreError {
        case .invalidValue: message = L10n.text("标签简称、颜色或位置无效。")
        case .staleTab: message = L10n.text("这枚标签已被移除或替换。请重新打开菜单。")
        case .unsupportedMetadata: message = L10n.text("无法读取这份版本的标签配置。原设置已保留。")
        case nil: message = error.localizedDescription
        }
        CaptureToast.shared.show(message, accent: .systemOrange)
    }

    func updateItem(_ item: EdgeTabItem) { if let store { change { try store.upsert(item) } } }
    func unset(_ identity: NoteAppearanceIdentity) { if let store { change { try store.remove(identity) } } }

    @discardableResult
    func setAppBindings(_ ids: [String], for identity: NoteAppearanceIdentity, expectedTabID: UUID) -> Bool {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !transitioningLibrary,
              move == nil, rank == nil, owner == nil, !nativeResize,
              !NoteWindowManager.shared.isTrackingWindowGeometry,
              libraryID == identity.libraryID, let store, let item = store.item(for: identity),
              item.tabID == expectedTabID,
              item.tabKind == .aiAction ? item.isAvailableInRail : NoteStore.shared.resolveAppearanceIdentity(identity) != nil else { return false }
        return change { try store.updateBindings(ids, for: identity, expectedTabID: expectedTabID) }
    }

    func nextOrder(on display: String, edge: EdgeTabSide) -> Int {
        (byID.values.filter { $0.displayKey == display && $0.preferredEdge == edge }.map(\.orderIndex).max() ?? -1) + 1
    }

    func optionsFor(_ identity: NoteAppearanceIdentity, at point: CGPoint, title: String) -> EdgeTabItem? {
        if let current = noteTab(for: identity) { return current }
        let display = topology?.display(at: point).flatMap { $0.persistable ? $0 : nil }
            ?? topology?.displays.first(where: { $0.isMain && $0.persistable })
        guard let display else { return nil }
        let edge = store?.anchor(libraryID: identity.libraryID, displayKey: display.key)?.preferredEdge ?? .right
        return EdgeTabItem(libraryID: identity.libraryID, noteID: identity.noteID,
                           label: EdgeTabItem.defaultLabel(for: title), preferredEdge: edge,
                           orderIndex: nextOrder(on: display.key, edge: edge), displayKey: display.key)
    }

    func optionsForAction(at point: CGPoint) -> EdgeTabItem? {
        guard let libraryID, !transitioningLibrary,
              let display = topology?.display(at: point).flatMap({ $0.persistable ? $0 : nil })
                ?? topology?.displays.first(where: { $0.isMain && $0.persistable }) else { return nil }
        let edge = store?.anchor(libraryID: libraryID, displayKey: display.key)?.preferredEdge ?? .right
        return EdgeTabItem(libraryID: libraryID, noteID: UUID(), tabKind: .aiAction, label: "AI",
                           preferredEdge: edge, orderIndex: nextOrder(on: display.key, edge: edge),
                           displayKey: display.key, aiAction: .init(preset: .summarize))
    }

    func removeAIAction(_ identity: NoteAppearanceIdentity, expectedTabID: UUID) {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !transitioningLibrary,
              !NoteWindowManager.shared.isTrackingWindowGeometry, libraryID == identity.libraryID, let store else { return }
        change { try store.removeAIAction(identity, expectedTabID: expectedTabID) }
    }

    func moveItem(_ identity: NoteAppearanceIdentity, by offset: Int) {
        guard let item = item(for: identity), let store else { return }
        let changes = appContext.moved(item.tabID, by: offset, among: store.items(in: identity.libraryID))
        guard !changes.isEmpty else { return }
        change { try store.updatePlacement(items: changes) }
    }

    private static func order(_ a: EdgeTabItem, _ b: EdgeTabItem) -> Bool {
        if a.orderIndex != b.orderIndex { return a.orderIndex < b.orderIndex }
        return a.tabID.uuidString < b.tabID.uuidString
    }

    func itemTitle(_ id: UUID) -> String? { noteInfo[id]?.id }
    func itemColor(_ item: EdgeTabItem) -> NSColor { noteInfo[item.tabID]?.color ?? color(for: item) }
}

private extension EdgeTabSide {
    var gestureSide: EdgeTabInteraction.Side { self == .left ? .left : .right }
}
