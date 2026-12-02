import AppKit
import QuartzCore

@MainActor
final class EdgeAppearancePicker: NSView {
    private static let extraSpineRowHeight: CGFloat = 16
    private static let matrixHeight: CGFloat = 234 + extraSpineRowHeight
    private static let sampleCaption = L10n.text("今日工作")
    private static let sampleSpineHeight = EdgeTabLayout.spineHeight(for: sampleCaption)
    static let preferredHeight = matrixHeight + 8 + sampleSpineHeight + 32
    override var intrinsicContentSize: NSSize { NSSize(width: 480, height: Self.preferredHeight) }
    override var isFlipped: Bool { true }

    private let onSelect: (EdgeEarPresentation, EdgeEarStyle) -> Bool
    private let presentations = EdgeEarPresentation.allCases
    private let styles = EdgeEarStyle.allCases
    private var rowLabels: [NSTextField] = []
    private var columnLabels: [NSTextField] = []
    private var choices: [Choice] = []
    private let preview = FullSizePreview()
    private weak var hoveredChoice: Choice?
    private weak var pendingExit: Choice?
    private var previewLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval?

    private struct HoverMotion {
        var value: CGFloat = 0
        var target: CGFloat = 0
        var moving: Bool { value != target }

        mutating func advance(delta: CFTimeInterval, response: CFTimeInterval) {
            value += (target - value) * CGFloat(-expm1(-delta / response))
            if abs(target - value) < 0.002 { value = target }
        }
    }

    init(presentation: EdgeEarPresentation, style: EdgeEarStyle,
         onSelect: @escaping (EdgeEarPresentation, EdgeEarStyle) -> Bool) {
        self.onSelect = onSelect
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: Self.preferredHeight))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L10n.text("边签形态"))

        func heading(_ title: String, column: Bool) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: title)
            field.font = .systemFont(ofSize: column ? 11 : 12, weight: column ? .medium : .semibold)
            field.textColor = column ? .secondaryLabelColor : .labelColor
            field.alignment = column ? .center : .natural
            field.maximumNumberOfLines = 2
            field.setAccessibilityElement(false)
            addSubview(field)
            return field
        }
        columnLabels = styles.map { heading($0.localizedTitle, column: true) }
        for form in presentations {
            rowLabels.append(heading(form.localizedTitle, column: false))
            for material in styles {
                let choice = Choice(presentation: form, style: material)
                choice.picker = self
                choices.append(choice)
                addSubview(choice)
            }
        }
        addSubview(preview)
        setAccessibilityChildren(choices)
        setSelection(presentation: presentation, style: style)
    }

    required init?(coder: NSCoder) { nil }

    func setSelection(presentation: EdgeEarPresentation, style: EdgeEarStyle) {
        for choice in choices {
            choice.chosen = choice.presentation == presentation && choice.style == style
        }
        updatePreview()
    }

    private func hover(_ choice: Choice, inside: Bool) {
        choice.setHovered(inside)
        if inside {
            pendingExit = nil
            if let previous = hoveredChoice, previous !== choice { previous.setHovered(false) }
            hoveredChoice = choice
            updatePreview()
            return
        } else if hoveredChoice === choice {
            // Adjacent tracking areas can deliver exit before enter within one event.
            // Keep the current material onscreen until the destination is known.
            pendingExit = choice
            DispatchQueue.main.async { [weak self, weak choice] in
                guard let self, let choice, self.pendingExit === choice else { return }
                self.pendingExit = nil
                self.hoveredChoice = nil
                self.updatePreview()
            }
        }
        requestPreviewFrames()
    }

    private func updatePreview() {
        guard let choice = hoveredChoice ?? choices.first(where: \.chosen) else { return }
        preview.show(choice.presentation, style: choice.style, hovered: hoveredChoice != nil)
        requestPreviewFrames()
    }

    private func requestPreviewFrames() {
        guard preview.moving || choices.contains(where: \.moving) else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let screen = window?.screen ?? NSScreen.main,
              window != nil else {
            advancePreviews(delta: .infinity)
            stopPreviewFrames()
            return
        }
        guard previewLink == nil else { return }
        let link = screen.displayLink(target: self, selector: #selector(displayPreviewFrame(_:)))
        previewLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func displayPreviewFrame(_ link: CADisplayLink) {
        guard previewLink === link else { return }
        let time = link.targetTimestamp
        let delta = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .infinity : max(0, time - (lastFrameTime ?? link.timestamp))
        lastFrameTime = time
        advancePreviews(delta: delta)
        if !preview.moving && !choices.contains(where: \.moving) { stopPreviewFrames() }
    }

    private func advancePreviews(delta: CFTimeInterval) {
        for choice in choices where choice.moving { choice.advance(delta: delta) }
        if preview.moving { preview.advance(delta: delta) }
    }

    private func stopPreviewFrames() {
        previewLink?.invalidate()
        previewLink = nil
        lastFrameTime = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let old = window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: old)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: old)
            resetPreviews()
        }
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged(_:)),
                name: NSWindow.willCloseNotification, object: newWindow)
            NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: newWindow)
        }
    }

    @objc private func windowVisibilityChanged(_ notification: Notification) {
        if notification.name == NSWindow.willCloseNotification || window?.occlusionState.contains(.visible) != true {
            resetPreviews()
        }
    }

    private func resetPreviews() {
        pendingExit = nil
        hoveredChoice = nil
        for choice in choices { choice.setHovered(false) }
        if let selected = choices.first(where: \.chosen) {
            preview.show(selected.presentation, style: selected.style, hovered: false)
        }
        advancePreviews(delta: .infinity)
        stopPreviewFrames()
    }

    @discardableResult private func choose(_ choice: Choice) -> Bool {
        guard onSelect(choice.presentation, choice.style) else { return false }
        setSelection(presentation: choice.presentation, style: choice.style)
        window?.makeFirstResponder(choice)
        return true
    }

    private func move(from choice: Choice, rows: Int, columns: Int) {
        guard let index = choices.firstIndex(of: choice) else { return }
        let row = index / styles.count + rows
        let column = index % styles.count + columns
        guard presentations.indices.contains(row), styles.indices.contains(column) else { return }
        choose(choices[row * styles.count + column])
    }

    override func layout() {
        super.layout()
        let rowLabelWidth: CGFloat = 87
        let gap: CGFloat = 5
        let headingHeight: CGFloat = 30
        guard bounds.width > rowLabelWidth + gap * 4 else { return }
        let columnWidth = (bounds.width - rowLabelWidth - gap * 4) / 4
        let rowHeight = (Self.matrixHeight - Self.extraSpineRowHeight - headingHeight - gap * 3) / 4
        func place(_ label: NSTextField, in space: NSRect) {
            let height = min(space.height, label.cell?.cellSize(forBounds: space).height ?? space.height)
            label.frame = NSRect(x: space.minX, y: floor(space.midY - height / 2), width: space.width, height: height)
        }
        for (column, label) in columnLabels.enumerated() {
            let x = rowLabelWidth + gap + CGFloat(column) * (columnWidth + gap)
            place(label, in: NSRect(x: x, y: 0, width: columnWidth, height: headingHeight))
        }
        for (row, label) in rowLabels.enumerated() {
            let y = headingHeight + CGFloat(row) * (rowHeight + gap)
            let height = presentations[row].isHorizontal ? rowHeight : rowHeight + Self.extraSpineRowHeight
            place(label, in: NSRect(x: 0, y: y, width: rowLabelWidth, height: height))
            for column in styles.indices {
                let x = rowLabelWidth + gap + CGFloat(column) * (columnWidth + gap)
                choices[row * styles.count + column].frame = NSRect(x: x, y: y, width: columnWidth, height: height)
            }
        }
        let previewY = Self.matrixHeight + 8
        preview.frame = NSRect(x: 0, y: previewY, width: bounds.width, height: max(0, bounds.height - previewY))
    }

    private final class SampleStack: NSView {
        private let front = EdgeEarView()
        private let back = EdgeEarView()
        private let thumbnail: Bool
        private var presentation: EdgeEarPresentation = .horizontalWave
        private var style: EdgeEarStyle?
        private var amount: CGFloat = 0
        private var scale: CGFloat = 1
        private var frontHeight: CGFloat = 0
        private var frontY: CGFloat = 0
        override var isFlipped: Bool { false }

        init(thumbnail: Bool) {
            self.thumbnail = thumbnail
            super.init(frame: .zero)
            clipsToBounds = true
            setAccessibilityElement(false)
            addSubview(back)
            addSubview(front)
            let paperEdge = NSShadow()
            paperEdge.shadowColor = NSColor.black.withAlphaComponent(0.27)
            paperEdge.shadowOffset = NSSize(width: 0, height: -1)
            paperEdge.shadowBlurRadius = 1.6
            front.wantsLayer = true
            front.shadow = paperEdge
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ form: EdgeEarPresentation, style material: EdgeEarStyle) {
            guard presentation != form || style != material else { return }
            presentation = form
            style = material
            let companion: EdgeEarPresentation
            switch form {
            case .horizontalWave: companion = .horizontalDrawer
            case .horizontalDrawer: companion = .horizontalGlass
            case .horizontalGlass: companion = .verticalSpine
            case .verticalSpine: companion = .horizontalWave
            }
            let backTitle = L10n.text("今日笔记")
            back.render(backTitle, name: backTitle, color: EdgeTabPalette.sample(for: companion), vertical: !form.isHorizontal,
                        side: .right, style: material, seed: .init(3), presentation: form)
            let title = EdgeAppearancePicker.sampleCaption
            front.render(title, name: title, color: EdgeTabPalette.sample(for: form), vertical: !form.isHorizontal,
                         side: .right, style: material, seed: .init(11),
                         todoProgress: thumbnail ? nil : TodoProgress(completed: 3, total: 5), presentation: form)
            for ear in [front, back] {
                ear.toolTip = nil
                ear.setAccessibilityElement(false)
            }
            needsLayout = true
        }

        func setAmount(_ value: CGFloat) {
            guard value != amount else { return }
            amount = value
            layoutFront()
        }

        override func layout() {
            super.layout()
            guard style != nil, bounds.width > 0, bounds.height > 0 else { return }
            let horizontal = presentation.isHorizontal
            frontHeight = horizontal ? presentation.height : EdgeAppearancePicker.sampleSpineHeight
            let backHeight = horizontal ? presentation.height : EdgeTabLayout.spineHeight(for: L10n.text("今日笔记"))
            let overlap = EdgeTabLayout.stackOverlap(for: presentation)
            let pairHeight = frontHeight + backHeight - overlap
            if thumbnail {
                // Crop the far end of the rear spine so the foreground caption can stay legible.
                let byHeight = horizontal ? bounds.height / pairHeight : max(1, bounds.height - 10) / frontHeight
                scale = min(0.85, bounds.width / (presentation.restWidth + 22), byHeight)
            } else {
                scale = 1
            }
            let visibleHeight = min(bounds.height, pairHeight * scale)
            let top = (bounds.height + visibleHeight) / 2
            frontY = top - frontHeight * scale
            let backWidth: CGFloat = thumbnail && presentation == .horizontalWave ? 58 : presentation.restWidth
            let backY = frontY + overlap * scale - backHeight * scale
            place(back, width: backWidth, height: backHeight, y: backY)
            layoutFront()
        }

        private func layoutFront() {
            guard frontHeight > 0, scale > 0 else { return }
            // Wave swatches show a partially revealed pair at thumbnail size. The full-size
            // stack always begins at the same resting width as the actual screen edge.
            let rest: CGFloat = thumbnail && presentation == .horizontalWave ? 92 : presentation.restWidth
            let end = min(presentation.pullWidth, bounds.width / scale)
            let width = rest + (end - rest) * amount
            place(front, width: width, height: frontHeight, y: frontY)
            front.setPresentationMotion(amount, breath: presentation == .horizontalGlass ? 0.78 * amount : 0)
        }

        private func place(_ view: NSView, width: CGFloat, height: CGFloat, y: CGFloat) {
            let rect = NSRect(x: bounds.maxX - width * scale, y: y, width: width * scale, height: height * scale)
            let canvas = NSRect(x: 0, y: 0, width: width, height: height)
            if view.frame != rect { view.frame = rect }
            if view.bounds != canvas { view.bounds = canvas }
        }
    }

    private final class FullSizePreview: NSView {
        private let stack = SampleStack(thumbnail: false)
        private let title = NSTextField(wrappingLabelWithString: "")
        private var presentation: EdgeEarPresentation = .horizontalWave
        private var material: EdgeEarStyle?
        private var motion = HoverMotion()
        var moving: Bool { motion.moving }

        override init(frame: NSRect) {
            super.init(frame: frame)
            title.font = .systemFont(ofSize: 12, weight: .medium)
            title.textColor = .secondaryLabelColor
            title.maximumNumberOfLines = 2
            title.setAccessibilityElement(false)
            addSubview(title)
            addSubview(stack)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { nil }

        func show(_ presentation: EdgeEarPresentation, style: EdgeEarStyle, hovered: Bool) {
            if self.presentation != presentation { motion = HoverMotion() }
            if self.presentation != presentation || material != style {
                self.presentation = presentation
                material = style
                title.stringValue = presentation.localizedTitle + " · " + style.localizedTitle
                stack.configure(presentation, style: style)
                needsLayout = true
            }
            motion.target = hovered ? 1 : 0
            stack.setAmount(motion.value)
        }

        func advance(delta: CFTimeInterval) {
            motion.advance(delta: delta, response: presentation.responseTime)
            stack.setAmount(motion.value)
        }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSColor.controlBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 0.7
            path.stroke()
        }

        override func layout() {
            super.layout()
            let stackWidth = presentation.pullWidth + 4
            stack.frame = CGRect(x: bounds.maxX - 1 - stackWidth, y: bounds.minY + 2,
                                 width: stackWidth, height: max(0, bounds.height - 4))
            let textWidth = max(1, stack.frame.minX - 24)
            let heightNeeded = title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 48)).height ?? 16
            title.frame = CGRect(x: 16, y: floor(bounds.midY - heightNeeded / 2), width: textWidth, height: heightNeeded)
        }
    }

    private final class Choice: NSButton {
        let presentation: EdgeEarPresentation
        let style: EdgeEarStyle
        weak var picker: EdgeAppearancePicker?
        var chosen = false {
            didSet {
                guard chosen != oldValue else { return }
                check.isHidden = !chosen
                needsDisplay = true
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }

        private let stack = SampleStack(thumbnail: true)
        private let check = NSImageView()
        private var area: NSTrackingArea?
        private var motion = HoverMotion()
        var moving: Bool { motion.moving }

        init(presentation: EdgeEarPresentation, style: EdgeEarStyle) {
            self.presentation = presentation
            self.style = style
            super.init(frame: .zero)
            setButtonType(.momentaryChange)
            isBordered = false
            title = ""
            focusRingType = .exterior
            target = self
            action = #selector(selectChoice)
            let name = presentation.localizedTitle + " · " + style.localizedTitle
            toolTip = name
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(name)
            setAccessibilityChildren([])

            stack.configure(presentation, style: style)
            addSubview(stack)
            check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            check.contentTintColor = .controlAccentColor
            check.isHidden = true
            check.setAccessibilityElement(false)
            addSubview(check)
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { false }
        override var acceptsFirstResponder: Bool { chosen }
        override func accessibilityValue() -> Any? { NSNumber(value: chosen) }
        override func accessibilityPerformPress() -> Bool { picker?.choose(self) ?? false }
        @objc private func selectChoice() { picker?.choose(self) }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
        override func keyDown(with event: NSEvent) {
            switch event.specialKey {
            case .leftArrow: picker?.move(from: self, rows: 0, columns: -1)
            case .rightArrow: picker?.move(from: self, rows: 0, columns: 1)
            case .upArrow: picker?.move(from: self, rows: -1, columns: 0)
            case .downArrow: picker?.move(from: self, rows: 1, columns: 0)
            case .carriageReturn, .enter: selectChoice()
            default:
                if event.charactersIgnoringModifiers == " " { selectChoice() }
                else { super.keyDown(with: event) }
            }
        }

        private var outline: NSBezierPath {
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { outline.fill() }
        override func draw(_ dirtyRect: NSRect) {
            let path = outline
            NSColor.controlBackgroundColor.setFill()
            path.fill()
            if chosen || motion.target > 0 {
                (chosen ? NSColor.controlAccentColor : NSColor.labelColor)
                    .withAlphaComponent(chosen ? 0.05 : 0.035).setFill()
                path.fill()
            }
            (chosen ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.lineWidth = chosen ? 1.6 : 0.7
            path.stroke()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                          owner: self, userInfo: nil)
            addTrackingArea(tracking)
            area = tracking
        }
        override func mouseEntered(with event: NSEvent) { picker?.hover(self, inside: true) }
        override func mouseExited(with event: NSEvent) { picker?.hover(self, inside: false) }

        func setHovered(_ inside: Bool) {
            let target: CGFloat = inside ? 1 : 0
            guard motion.target != target else { return }
            motion.target = target
            needsDisplay = true
        }

        func advance(delta: CFTimeInterval) {
            motion.advance(delta: delta, response: presentation.responseTime)
            stack.setAmount(motion.value)
        }

        override func layout() {
            super.layout()
            stack.frame = bounds.insetBy(dx: 6, dy: 4)
            check.frame = CGRect(x: 4, y: bounds.maxY - 15, width: 11, height: 11)
        }
    }
}
