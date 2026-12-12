import AppKit
import SwiftUI

/// Field-level edits let the caller merge into the target's latest stored value.
enum NoteAppearanceEdit: Equatable {
    case background(String?)
    case theme(String?)
    case opacity(Double?)
    case reset

    func applying(to appearance: NoteAppearanceOverrides) -> NoteAppearanceOverrides {
        var result = appearance
        switch self {
        case .background(let value): result.background = value
        case .theme(let value): result.theme = value
        case .opacity(let value): result.opacity = value
        case .reset: result = .init()
        }
        return result
    }
}

final class NoteAppearancePopover: NSObject, NSPopoverDelegate {
    static let shared = NoteAppearancePopover()

    private var popover: NSPopover?
    private var session: NoteAppearancePopoverSession?
    private var escapeMonitor: Any?
    private var anchorCloseObserver: NSObjectProtocol?

    func show(relativeTo rect: NSRect, of anchor: NSView, targetTitle: String,
              initial: NoteAppearanceOverrides, defaults: NoteAppearanceOverrides,
              isDefaults: Bool = false, onPreview: @escaping (NoteAppearanceOverrides?) -> Void,
              onCommit: @escaping (NoteAppearanceEdit) -> Bool, onClose: @escaping () -> Void = {},
              openDefaults: (() -> Void)? = nil) {
        close()
        guard let anchorWindow = anchor.window, anchorWindow.isVisible else { return }

        let activePopover = NSPopover()
        let activeSession = NoteAppearancePopoverSession(
            initial: initial, defaults: defaults, isDefaults: isDefaults,
            onPreview: onPreview, onCommit: onCommit, onClose: onClose,
            onInvalid: { [weak self, weak activePopover] in
                if let activePopover, self?.popover === activePopover { self?.close() }
            }
        )
        let closeActive = { [weak self, weak activePopover] in
            if let activePopover, self?.popover === activePopover { self?.close() }
        }
        let openGlobal = openDefaults.map { open in
            { [weak self, weak activePopover] in
                guard let activePopover, self?.popover === activePopover else { return }
                self?.close()
                open()
            }
        }
        let availableHeight = anchorWindow.screen?.visibleFrame.height ?? 680
        let gridHeight = max(108, min(228, availableHeight - 260))
        let view = NoteAppearanceContent(session: activeSession, title: targetTitle, gridHeight: gridHeight,
                                         close: closeActive, openDefaults: openGlobal)
        activePopover.contentViewController = NSHostingController(rootView: view)
        activePopover.behavior = .transient
        activePopover.delegate = self
        popover = activePopover
        session = activeSession
        activePopover.show(relativeTo: rect, of: anchor, preferredEdge: .minY)
        guard activePopover.isShown else { finish(activePopover); return }
        activePopover.contentViewController?.view.window?.appearance = anchorWindow.effectiveAppearance
        activePopover.contentViewController?.view.window?.sharingType = Settings.shared.windowSharingType
        anchorCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: anchorWindow, queue: .main
        ) { _ in closeActive() }

        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak activePopover, weak anchorWindow] event in
            guard event.keyCode == 53, event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty,
                  let activePopover, activePopover.isShown, let eventWindow = event.window,
                  NSApp.isActive || eventWindow === anchorWindow || eventWindow === activePopover.contentViewController?.view.window
            else { return event }
            closeActive()
            return nil
        }
    }

    func hideForMeetingPrivacy() {
        popover?.animates = false
        close()
    }

    func close() {
        guard let activePopover = popover else { return }
        finish(activePopover)
        activePopover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover { finish(closed) }
    }

    private func finish(_ closed: NSPopover) {
        guard popover === closed else { return }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        if let anchorCloseObserver { NotificationCenter.default.removeObserver(anchorCloseObserver) }
        anchorCloseObserver = nil
        popover = nil
        let finished = session
        session = nil
        finished?.close()
    }
}

enum NoteAppearanceBackgroundChoice: Hashable {
    case inherit
    case solid
    case texture(String)

    var key: String? {
        switch self {
        case .inherit: return nil
        case .solid: return "none"
        case .texture(let key): return key
        }
    }
}

final class NoteAppearancePopoverSession: ObservableObject {
    @Published private(set) var current: NoteAppearanceOverrides
    @Published private(set) var hoveredBackground: NoteAppearanceBackgroundChoice?
    @Published private(set) var stagedOpacity: Double?

    let defaults: NoteAppearanceOverrides
    let isDefaults: Bool
    private var isOpen = true
    private var sentPreview: NoteAppearanceOverrides?
    private let onPreview: (NoteAppearanceOverrides?) -> Void
    private let onCommit: (NoteAppearanceEdit) -> Bool
    private let onClose: () -> Void
    private let onInvalid: () -> Void

    init(initial: NoteAppearanceOverrides, defaults: NoteAppearanceOverrides, isDefaults: Bool,
         onPreview: @escaping (NoteAppearanceOverrides?) -> Void,
         onCommit: @escaping (NoteAppearanceEdit) -> Bool, onClose: @escaping () -> Void,
         onInvalid: @escaping () -> Void) {
        current = initial
        self.defaults = defaults
        self.isDefaults = isDefaults
        self.onPreview = onPreview
        self.onCommit = onCommit
        self.onClose = onClose
        self.onInvalid = onInvalid
    }

    var displayedOpacity: Double {
        stagedOpacity ?? current.opacity ?? (isDefaults ? 1 : defaults.opacity ?? 1)
    }

    func setBackgroundPreview(_ choice: NoteAppearanceBackgroundChoice) {
        guard isOpen, hoveredBackground != choice else { return }
        hoveredBackground = choice
        publishPreview()
    }

    func clearBackgroundPreview(_ choice: NoteAppearanceBackgroundChoice) {
        guard isOpen, hoveredBackground == choice else { return }
        hoveredBackground = nil
        publishPreview()
    }

    func setOpacityPreview(_ value: Double) {
        guard isOpen else { return }
        stagedOpacity = value
        publishPreview()
    }

    func commit(_ edit: NoteAppearanceEdit) {
        guard isOpen else { return }
        let next = edit.applying(to: current)
        if next != current {
            guard onCommit(edit) else { onInvalid(); return }
            guard isOpen else { return }
            current = next
        }
        switch edit {
        case .background: hoveredBackground = nil
        case .opacity: stagedOpacity = nil
        case .reset: hoveredBackground = nil; stagedOpacity = nil
        case .theme: break
        }
        publishPreview()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        hoveredBackground = nil
        stagedOpacity = nil
        if sentPreview != nil {
            sentPreview = nil
            onPreview(nil)
        }
        onClose()
    }

    private func publishPreview() {
        var preview = current
        if let hoveredBackground { preview.background = hoveredBackground.key }
        if let stagedOpacity { preview.opacity = stagedOpacity }
        let pending = preview == current ? nil : preview
        guard sentPreview != pending else { return }
        sentPreview = pending
        onPreview(pending)
    }
}

private struct NoteAppearanceContent: View {
    @ObservedObject var session: NoteAppearancePopoverSession
    let title: String
    let gridHeight: CGFloat
    let close: () -> Void
    let openDefaults: (() -> Void)?

    private struct BackgroundTile: Identifiable {
        let choice: NoteAppearanceBackgroundChoice
        let label: String
        let thumbnail: NSImage?
        var id: String { choice.key ?? "inherit" }
    }

    private static let tiles = BackgroundCatalog.all.compactMap { option -> BackgroundTile? in
        guard NoteAppearance.isTextureInstalled(option.key),
              let image = BackgroundCatalog.thumbnail(for: option.key) else { return nil }
        return .init(choice: .texture(option.key), label: option.label, thumbnail: image)
    }

    private var backgroundTiles: [BackgroundTile] {
        let solid = BackgroundTile(choice: .solid, label: L10n.text("纯色"), thumbnail: nil)
        guard !session.isDefaults else { return [solid] + Self.tiles }
        let inherited = Self.tiles.first { $0.choice.key == session.defaults.background }?.thumbnail
        return [.init(choice: .inherit, label: L10n.text("继承默认"), thumbnail: inherited), solid] + Self.tiles
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            Divider()
            backgroundSection
            themeSection
            opacitySection
            Divider()
            HStack {
                Button(session.isDefaults ? L10n.text("恢复初始外观") : L10n.text("恢复默认")) {
                    session.commit(.reset)
                }
                .accessibilityIdentifier("appearance.reset")
                Spacer()
                if let openDefaults {
                    Button(L10n.text("设置默认外观"), action: openDefaults)
                        .accessibilityIdentifier("appearance.defaults")
                }
            }
            .buttonStyle(.link)
        }
        .padding(15)
        .frame(width: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityIdentifier("appearance.popover")
        .onExitCommand(perform: close)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.isDefaults ? L10n.text("默认外观") : title)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(session.isDefaults ? L10n.text("用于继承默认外观的笔记") : L10n.text("仅这篇"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("appearance.scope")
            }
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("关闭外观"))
            .accessibilityIdentifier("appearance.close")
        }
    }

    private var backgroundSection: some View {
        let currentKey = session.current.background ?? (session.isDefaults ? "none" : session.defaults.background ?? "none")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.text("背景")).font(.subheadline.weight(.medium))
                if currentKey != "none", !Self.tiles.contains(where: { $0.choice.key == currentKey }) {
                    Text(L10n.text("原纸纹不可用，暂用纯色"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 8) {
                    ForEach(backgroundTiles, content: tile)
                }
                .padding(2)
            }
            .frame(height: gridHeight)
        }
    }

    private func tile(_ tile: BackgroundTile) -> some View {
        let current = session.current.background ?? (session.isDefaults ? "none" : nil)
        let selected = tile.choice.key == current
        let hovered = tile.choice == session.hoveredBackground

        return Button {
            session.commit(.background(tile.choice.key))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    if let thumbnail = tile.thumbnail {
                        Color.clear.overlay {
                            Image(nsImage: thumbnail).resizable().scaledToFill()
                        }
                    } else {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(nsColor: .textBackgroundColor))
                            .overlay {
                                Image(systemName: tile.choice == .inherit ? "arrow.turn.down.right" : "rectangle")
                                    .foregroundStyle(.secondary)
                            }
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(3)
                    }
                }
                .frame(height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(selected ? Color.accentColor : .secondary.opacity(hovered ? 0.6 : 0.20),
                                      lineWidth: selected ? 1.5 : 1)
                }
                Text(tile.label)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tile.label)
        .accessibilityLabel(tile.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("appearance.background.\(tile.id)")
        .onHover { inside in
            if inside { session.setBackgroundPreview(tile.choice) }
            else { session.clearBackgroundPreview(tile.choice) }
        }
    }

    private var themeSection: some View {
        let selection = Binding(
            get: { session.current.theme ?? (session.isDefaults ? "auto" : "inherit") },
            set: { session.commit(.theme($0 == "inherit" ? nil : $0)) }
        )
        return VStack(alignment: .leading, spacing: 5) {
            Text(L10n.text("主题")).font(.subheadline.weight(.medium))
            Picker(L10n.text("主题"), selection: selection) {
                if !session.isDefaults { Text(L10n.text("继承默认")).tag("inherit") }
                Text(L10n.text("自动")).tag("auto")
                Text(L10n.text("浅色")).tag("light")
                Text(L10n.text("深色")).tag("dark")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("appearance.theme")
        }
    }

    private var opacitySection: some View {
        let inherit = Binding(
            get: { session.current.opacity == nil },
            set: { session.commit(.opacity($0 ? nil : NoteOpacitySlider.snapped(session.displayedOpacity))) }
        )
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(L10n.text("透明度")).font(.subheadline.weight(.medium))
                Text(session.displayedOpacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("appearance.opacity.readout")
                Spacer()
                if !session.isDefaults {
                    Toggle(L10n.text("继承默认"), isOn: inherit)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .accessibilityIdentifier("appearance.opacity.inherit")
                }
            }
            NoteOpacityControl(value: session.displayedOpacity, preview: session.setOpacityPreview,
                               commit: { session.commit(.opacity($0)) }, cancel: close)
                .frame(height: 24)
        }
    }
}

private struct NoteOpacityControl: NSViewRepresentable {
    let value: Double
    let preview: (Double) -> Void
    let commit: (Double) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> NoteOpacitySlider {
        let slider = NoteOpacitySlider(frame: .zero)
        slider.minValue = 0.35
        slider.maxValue = 1
        slider.target = slider
        slider.action = #selector(NoteOpacitySlider.adjustFromAccessibility(_:))
        slider.setAccessibilityLabel(L10n.text("透明度"))
        slider.setAccessibilityIdentifier("appearance.opacity.slider")
        return slider
    }

    func updateNSView(_ slider: NoteOpacitySlider, context: Context) {
        slider.preview = preview
        slider.commit = commit
        slider.cancel = cancel
        if !slider.isPointerTracking { slider.doubleValue = value }
    }
}

/// Uses the native slider's drawing and accessibility with non-blocking pointer tracking,
/// so Escape and popover close can discard a preview even before mouse-up.
final class NoteOpacitySlider: NSSlider {
    private(set) var isPointerTracking = false
    var preview: ((Double) -> Void)?
    var commit: ((Double) -> Void)?
    var cancel: (() -> Void)?
    private var knobOffset: CGFloat = 0

    static func snapped(_ value: Double) -> Double {
        min(1, max(0.35, (value * 20).rounded() / 20))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let x = convert(event.locationInWindow, from: nil).x
        let knob = (cell as? NSSliderCell)?.knobRect(flipped: isFlipped) ?? .zero
        knobOffset = x >= knob.minX && x <= knob.maxX ? x - knob.midX : 0
        isPointerTracking = true
        moveKnob(to: x)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPointerTracking else { return }
        moveKnob(to: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        guard isPointerTracking else { return }
        moveKnob(to: convert(event.locationInWindow, from: nil).x)
        finish(at: doubleValue)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: isPointerTracking = false; cancel?()
        case 123, 125: finish(at: Self.snapped(doubleValue) - 0.05)
        case 124, 126: finish(at: Self.snapped(doubleValue) + 0.05)
        case 115: finish(at: minValue)
        case 119: finish(at: maxValue)
        case 36, 76: finish(at: doubleValue)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        finish(at: Self.snapped(doubleValue) + 0.05)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        finish(at: Self.snapped(doubleValue) - 0.05)
        return true
    }

    @objc func adjustFromAccessibility(_ sender: Any?) {
        finish(at: doubleValue)
    }

    private func moveKnob(to x: CGFloat) {
        let bar = (cell as? NSSliderCell)?.barRect(flipped: isFlipped) ?? .zero
        let track = bar.width >= 2 ? bar : bounds.insetBy(dx: 7, dy: 0)
        let fraction = min(1, max(0, (x - knobOffset - track.minX) / max(1, track.width)))
        doubleValue = minValue + Double(fraction) * (maxValue - minValue)
        preview?(doubleValue)
    }

    private func finish(at value: Double) {
        isPointerTracking = false
        doubleValue = Self.snapped(value)
        commit?(doubleValue)
    }
}
