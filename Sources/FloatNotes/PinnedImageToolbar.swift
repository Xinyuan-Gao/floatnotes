import AppKit

class PinnedImageButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PinnedImageToolbarButton: PinnedImageButton {
    private var selected = false
    private var hovering = false
    private var tracking: NSTrackingArea?
    let swatch: NSColor?
    var drawsCenteredTitle = false
    var weightDotDiameter: CGFloat?

    init(swatch: NSColor? = nil) {
        self.swatch = swatch
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        focusRingType = .none
        font = .systemFont(ofSize: 11, weight: .medium)
        cell?.lineBreakMode = .byTruncatingTail
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateSelection(_ selected: Bool) {
        self.selected = selected
        state = selected ? .on : .off
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        if let window {
            hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            updateAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let accent = NSColor.controlAccentColor
        let background: NSColor
        if swatch == nil && selected {
            background = accent.withAlphaComponent(0.17)
        } else if isEnabled && hovering {
            background = NSColor.labelColor.withAlphaComponent(0.09)
        } else {
            background = .clear
        }
        contentTintColor = selected ? accent : .labelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = background.cgColor
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let diameter = weightDotDiameter {
            (selected ? NSColor.controlAccentColor : NSColor.labelColor).setFill()
            let rect = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                              width: diameter, height: diameter)
            NSBezierPath(ovalIn: rect).fill()
            return
        }
        if drawsCenteredTitle {
            let text = NSAttributedString(string: title, attributes: [
                .font: font ?? NSFont.systemFont(ofSize: 11),
                .foregroundColor: selected ? NSColor.controlAccentColor : NSColor.labelColor,
            ])
            let size = text.size()
            text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
            return
        }
        guard let swatch else { super.draw(dirtyRect); return }
        let diameter = min(11.5, bounds.width - 4, bounds.height - 4)
        guard diameter > 0 else { return }
        let rect = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                          width: diameter, height: diameter)
        let dot = NSBezierPath(ovalIn: rect)
        swatch.setFill()
        dot.fill()
        NSColor.labelColor.withAlphaComponent(0.24).setStroke()
        dot.lineWidth = 0.7
        dot.stroke()
        if selected {
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -2, dy: -2))
            ring.lineWidth = 1.4
            ring.stroke()
        }
    }
}

private final class PinnedImageCapsule: NSVisualEffectView {
    init(label: String, identifier: String) {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
        setAccessibilityIdentifier(identifier)
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.2)
                                   : NSColor.black.withAlphaComponent(0.14)).cgColor
    }
}

/// 居中显示常用工具；选中工具后，在其上方提供对应的属性控件。
final class PinnedImageToolbar: NSView {
    private typealias Options = PinnedAnnotation.Options
    private typealias Tool = PinnedAnnotation.Tool
    private typealias Ink = PinnedAnnotation.Ink

    var onTool: ((PinnedAnnotation.Tool) -> Void)?
    var onOptions: ((PinnedAnnotation.Options) -> Void)?
    var onUndo: (() -> Void)?
    var onOCR: (() -> Void)?
    var onAI: (() -> Void)?
    var onInsert: (() -> Void)?
    var onCopy: (() -> Void)?
    var onOverflow: ((NSButton) -> Void)?

    private let strip = PinnedImageCapsule(label: L10n.text("钉图标注工具栏"), identifier: "PinnedImageTools")
    private let properties = PinnedImageCapsule(label: L10n.text("钉图标注属性栏"), identifier: "PinnedImageOptions")
    private var aiEnabled = false
    private var tool: Tool?
    private var options: Options?

    private lazy var toolButtons = Tool.allCases.map { kind in
        let label = kind == .rectangle ? L10n.text("图形") : kind.title
        let button = button(kind.symbol, label, "PinnedImageTool\(kind.rawValue)",
                            in: strip, action: #selector(selectTool(_:)))
        if kind == .text {
            button.title = "T"
            button.imagePosition = .noImage
            button.font = .systemFont(ofSize: 13, weight: .semibold)
        }
        button.tag = kind.rawValue
        button.setButtonType(.toggle)
        return button
    }
    private lazy var undo = button("arrow.uturn.backward", L10n.text("撤销标注（⌘Z）"), "PinnedImageUndo",
                                   in: strip, action: #selector(runUndo))
    private lazy var ocr = button("text.viewfinder", L10n.text("OCR 识字（⌘T）"), "PinnedImageOCR",
                                  in: strip, action: #selector(runOCR))
    private lazy var ai = button("sparkles", L10n.text("问 AI"), "PinnedImageAI",
                                 in: strip, action: #selector(runAI))
    private lazy var insert = button("plus.rectangle.on.rectangle", L10n.text("存进笔记"), "PinnedImageInsert",
                                     in: strip, action: #selector(runInsert))
    private lazy var copy = button("doc.on.doc", L10n.text("复制图片（⌘C）"), "PinnedImageCopy",
                                   in: strip, action: #selector(runCopy))
    private lazy var overflow = button("ellipsis", L10n.text("钉图工具"), "PinnedImageMore",
                                       in: strip, action: #selector(showOverflow(_:)))
    private lazy var optionsOverflow = button("slider.horizontal.3", L10n.text("标注属性"), "PinnedImageOptionsMore",
                                              in: strip, action: #selector(showOptions(_:)))
    private lazy var style: PinnedImageToolbarButton = {
        let control = button("chevron.down", L10n.text("标注样式"), "PinnedImageStyle", in: properties,
                             action: #selector(showStyles(_:)))
        control.image = control.image?.withSymbolConfiguration(.init(pointSize: 8, weight: .medium))
        control.imagePosition = .imageTrailing
        return control
    }()
    private lazy var weights = (0..<4).map { index in
        let button = button(nil, L10n.text("标注粗细"), "PinnedImageWeight\(index)",
                            in: properties, action: #selector(selectWeight(_:)))
        button.drawsCenteredTitle = true
        button.tag = index
        button.setButtonType(.toggle)
        return button
    }
    private lazy var inks = Ink.allCases.map { ink in
        let button = button(nil, L10n.text("颜色 · \(ink.title)"), "PinnedImageInk\(ink.rawValue)", in: properties,
                            action: #selector(selectInk(_:)), swatch: ink.color)
        button.tag = ink.rawValue
        button.setButtonType(.toggle)
        return button
    }
    private lazy var stripDividers = (0..<2).map { _ in divider(in: strip) }
    private lazy var propertyDividers = (0..<2).map { _ in divider(in: properties) }
    private var stripButtons: [PinnedImageToolbarButton] { toolButtons + [undo, ocr, ai, insert, copy, overflow, optionsOverflow] }
    private lazy var fontChoice = button("textformat", L10n.text("字体"), "PinnedImageFont", in: properties,
                                         action: #selector(showFonts(_:)))
    private var propertyButtons: [PinnedImageToolbarButton] { [style, fontChoice] + weights + inks }
    private var weightTitles: [String] {
        switch tool {
        case .mosaic: [L10n.text("小"), L10n.text("中"), L10n.text("大")]
        case .text: [L10n.text("小"), L10n.text("中"), L10n.text("大"), L10n.text("特大")]
        default: [L10n.text("细"), L10n.text("中"), L10n.text("粗")]
        }
    }
    private var weightLabel: String {
        switch tool {
        case .mosaic: L10n.text("马赛克强度")
        case .text: L10n.text("文字大小")
        default: L10n.text("粗细")
        }
    }

    init() {
        super.init(frame: .zero)
        addSubview(strip)
        addSubview(properties)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        for capsule in [properties, strip] where !capsule.isHidden && capsule.frame.contains(local) {
            if let button = capsule.hitTest(local) as? PinnedImageButton { return button }
        }
        return nil
    }

    private func button(_ symbol: String?, _ label: String, _ identifier: String, in capsule: NSView,
                        action: Selector, swatch: NSColor? = nil) -> PinnedImageToolbarButton {
        let result = PinnedImageToolbarButton(swatch: swatch)
        if let symbol {
            result.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            result.imagePosition = .imageOnly
            result.imageScaling = .scaleNone
        }
        result.target = self
        result.action = action
        result.toolTip = label
        result.setAccessibilityLabel(label)
        result.setAccessibilityIdentifier(identifier)
        capsule.addSubview(result)
        return result
    }

    private func divider(in capsule: NSView) -> NSBox {
        let divider = NSBox()
        divider.boxType = .custom
        divider.titlePosition = .noTitle
        divider.fillColor = .separatorColor
        divider.borderWidth = 0
        capsule.addSubview(divider)
        return divider
    }

    func update(tool: PinnedAnnotation.Tool?, options: PinnedAnnotation.Options?, canUndo: Bool, isWorking: Bool,
                aiEnabled: Bool = false) {
        self.aiEnabled = aiEnabled
        self.tool = tool
        self.options = options
        for (kind, button) in zip(Tool.allCases, toolButtons) { button.updateSelection(kind == tool) }
        undo.isEnabled = canUndo
        ocr.isEnabled = !isWorking
        insert.isEnabled = !isWorking
        if let options {
            fontChoice.toolTip = L10n.text("字体") + " · " + FontCatalog.label(for: options.fontFamily)
            fontChoice.setAccessibilityValue(FontCatalog.label(for: options.fontFamily))
            let label = options.style.title
            style.title = label
            style.toolTip = L10n.text("标注样式 · \(label)")
            style.setAccessibilityValue(label)
            for (index, title) in weightTitles.enumerated() {
                let button = weights[index]
                button.title = title
                button.weightDotDiameter = tool == .text || tool == .mosaic ? nil : [CGFloat(2.5), 4, 7][index]
                button.toolTip = "\(weightLabel) · \(title)"
                button.setAccessibilityLabel(button.toolTip)
                button.updateSelection(index == options.weight)
            }
            for (ink, button) in zip(Ink.allCases, inks) { button.updateSelection(ink == options.ink) }
        }
        layoutCapsules()
    }

    func layout(in bounds: CGRect) {
        frame = bounds
        layoutCapsules()
    }

    private typealias Slot = (view: NSView, width: CGFloat)

    private func layoutCapsules() {
        (stripButtons + propertyButtons + stripDividers + propertyDividers).forEach { $0.isHidden = true }
        properties.isHidden = true

        let available = bounds.width - 12
        guard available >= 36, bounds.height >= 35 else {
            strip.isHidden = true
            return
        }
        strip.isHidden = false
        let iconWidth: CGFloat = aiEnabled && available < 260 ? 22 : 23
        let dividerWidth: CGFloat = 6
        let mainIconWidth = 10 + CGFloat(toolButtons.count + (aiEnabled ? 5 : 4)) * iconWidth + 2 * dividerWidth
        let ocrShortWidth: CGFloat = 42
        let ocrFullWidth: CGFloat = 82
        let insertTitleWidth: CGFloat = 72
        let copyTitleWidth: CGFloat = 49
        let aiTitleWidth: CGFloat = 65
        let hasOptions = tool != nil && options != nil
        let showAI = aiEnabled && available >= mainIconWidth + (ocrShortWidth - iconWidth) + (aiTitleWidth - iconWidth)
        let availableWithoutAITitle = available - (showAI ? aiTitleWidth - iconWidth : 0)
        let showOCR = availableWithoutAITitle >= mainIconWidth + (ocrShortWidth - iconWidth)
        let showInsert = availableWithoutAITitle >= mainIconWidth + (ocrShortWidth - iconWidth) + (insertTitleWidth - iconWidth)
        let showOCRTitle = availableWithoutAITitle >= mainIconWidth + (ocrFullWidth - iconWidth) + (insertTitleWidth - iconWidth)
        let showCopy = availableWithoutAITitle >= mainIconWidth + (ocrFullWidth - iconWidth) + (insertTitleWidth - iconWidth)
            + (copyTitleWidth - iconWidth)
        caption(ocr, showOCRTitle ? L10n.text("OCR 识字") : (showOCR ? "OCR" : ""))
        caption(ai, showAI ? L10n.text("问 AI") : "")
        caption(insert, showInsert ? L10n.text("存进笔记") : "")
        caption(copy, showCopy ? L10n.text("复制") : "")

        let first = toolButtons.map { ($0, iconWidth) as Slot }
        let undoGroup: [Slot] = [(stripDividers[0], dividerWidth), (undo, iconWidth)]
        var actions: [Slot] = [(ocr, showOCRTitle ? ocrFullWidth : (showOCR ? ocrShortWidth : iconWidth))]
        if aiEnabled { actions.append((ai, showAI ? aiTitleWidth : iconWidth)) }
        actions += [(insert, showInsert ? insertTitleWidth : iconWidth), (copy, showCopy ? copyTitleWidth : iconWidth)]
        let single = [first + undoGroup + [(stripDividers[1], dividerWidth)] + actions]
        var compactActions: [Slot] = [(ocr, 42)]
        if aiEnabled { compactActions.append((ai, iconWidth)) }
        compactActions += [(insert, 64), (copy, 44)]
        let stacked = [first + undoGroup, compactActions]
        let mainRows: [[Slot]]
        if width(of: single) <= available {
            mainRows = single
        } else if width(of: stacked) <= available && height(of: stacked) + 28 <= bounds.height {
            caption(ocr, "OCR")
            caption(ai, "")
            caption(insert, L10n.text("存进笔记"))
            caption(copy, L10n.text("复制"))
            mainRows = stacked
        } else {
            mainRows = [[(overflow, 28)]]
        }

        let propertyRows = hasOptions ? rowsForProperties(available: available) : []
        if hasOptions, propertyRows.isEmpty || height(of: mainRows) + height(of: propertyRows) + 32 > bounds.height {
            let buttonWidth = min(28, (available - 10) / 2)
            place([[(overflow, buttonWidth), (optionsOverflow, buttonWidth)]], capsule: strip, y: 6)
        } else {
            place(mainRows, capsule: strip, y: 6)
            if !propertyRows.isEmpty {
                place(propertyRows, capsule: properties, y: strip.frame.maxY + 6)
            }
        }
    }

    private func rowsForProperties(available: CGFloat) -> [[Slot]] {
        let compact = available < 300
        let colorSlots: [Slot] = tool == .mosaic ? [] : inks.map { ($0, compact ? 16 : 22) }
        let weightSlots: [Slot] = weights.prefix(weightTitles.count).enumerated().map {
            ($0.element, compact ? ($0.offset == 3 ? 23 : 18) : 27)
        }
        let secondDivider: [Slot] = colorSlots.isEmpty ? [] : [(propertyDividers[1], 6)]
        let remainder: [Slot] = (tool == .text ? [(fontChoice, CGFloat(28))] : []) + [(propertyDividers[0], CGFloat(6))] + weightSlots
        let reserved = width(of: [remainder + secondDivider + colorSlots])
        if available - reserved >= 48 {
            let styleWidth = configureStyle(available: available - reserved)
            return [[(style, styleWidth)] + remainder + secondDivider + colorSlots]
        }
        let stackedReserve = width(of: [remainder])
        guard !colorSlots.isEmpty, available - stackedReserve >= 48, width(of: [colorSlots]) <= available else {
            return []
        }
        return [[(style, configureStyle(available: available - stackedReserve))] + remainder, colorSlots]
    }

    private func configureStyle(available: CGFloat) -> CGFloat {
        guard let current = options?.style else { return 48 }
        let font = style.font ?? NSFont.systemFont(ofSize: 11)
        func width(_ caption: String) -> CGFloat {
            max(48, ceil((caption as NSString).size(withAttributes: [.font: font]).width) + 18)
        }
        let full = current.title
        let compact: String
        switch current {
        case .solidArrow: compact = L10n.text("实心箭头")
        case .lineArrow: compact = L10n.text("折线箭头")
        case .highlighter: compact = L10n.text("荧光笔")
        case .pen: compact = L10n.text("自由画笔")
        case .labelText: compact = L10n.text("标签")
        default: compact = full
        }
        let caption = width(full) <= available ? full : compact
        style.title = caption
        return min(available, width(caption))
    }

    private func caption(_ button: NSButton, _ title: String) {
        button.title = title
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }

    private func width(of rows: [[Slot]]) -> CGFloat {
        10 + (rows.map { $0.reduce(CGFloat(0)) { $0 + $1.width } }.max() ?? 0)
    }

    private func height(of rows: [[Slot]]) -> CGFloat { 8 + 25 * CGFloat(rows.count) }

    private func place(_ rows: [[Slot]], capsule: NSView, y: CGFloat) {
        let width = width(of: rows), height = height(of: rows)
        capsule.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: y, width: width, height: height)
        capsule.isHidden = false
        for (rowIndex, row) in rows.enumerated() {
            let bottom = 4 + 25 * CGFloat(rows.count - rowIndex - 1)
            var x = (width - row.reduce(CGFloat(0)) { $0 + $1.width }) / 2
            for (view, slotWidth) in row {
                view.isHidden = false
                if view is NSBox {
                    view.frame = CGRect(x: x + (slotWidth / 2).rounded(.down), y: bottom + 5, width: 1, height: 15)
                } else {
                    view.frame = CGRect(x: x, y: bottom, width: slotWidth, height: 25)
                }
                x += slotWidth
            }
        }
    }

    private func show(_ menu: NSMenu, by button: NSButton) {
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.maxY + 2), in: button)
    }

    private func buildStyleMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.text("样式"))
        for (index, choice) in (tool?.styles ?? []).enumerated() {
            addItem(choice.title, to: menu, action: #selector(selectStyle(_:)), tag: index,
                    selected: choice == options?.style)
        }
        return menu
    }

    private func addItem(_ title: String, to menu: NSMenu, action: Selector, tag: Int, selected: Bool) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.tag = tag
        item.state = selected ? .on : .off
    }

    private func changeOptions(_ apply: (inout Options) -> Void) {
        guard var options else { return }
        apply(&options)
        onOptions?(options)
    }

    @objc private func selectTool(_ sender: NSButton) {
        if let tool = Tool(rawValue: sender.tag) { onTool?(tool) }
    }

    private func optionTag(_ sender: Any) -> Int? {
        (sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag
    }

    @objc private func selectWeight(_ sender: Any) {
        if let tag = optionTag(sender) { changeOptions { $0.weight = tag } }
    }

    @objc private func selectInk(_ sender: Any) {
        if let tag = optionTag(sender), let ink = Ink(rawValue: tag) { changeOptions { $0.ink = ink } }
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let tool, tool.styles.indices.contains(sender.tag) else { return }
        changeOptions { $0.style = tool.styles[sender.tag] }
    }

    func buildFontMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.text("字体"))
        for (index, font) in FontCatalog.all.enumerated() {
            let item = NSMenuItem(title: font.label, action: #selector(selectFont(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = font.key == options?.fontFamily ? .on : .off
            item.attributedTitle = NSAttributedString(string: font.label, attributes: [
                .font: FontCatalog.nativeFont(for: font.key, size: 14)
            ])
            menu.addItem(item)
        }
        return menu
    }

    @objc private func selectFont(_ sender: NSMenuItem) {
        guard FontCatalog.all.indices.contains(sender.tag) else { return }
        changeOptions { $0.fontFamily = FontCatalog.all[sender.tag].key }
    }

    @objc private func showFonts(_ sender: NSButton) { show(buildFontMenu(), by: sender) }

    @objc private func showStyles(_ sender: NSButton) { show(buildStyleMenu(), by: sender) }

    @objc private func showOptions(_ sender: NSButton) {
        let menu = buildStyleMenu()
        if tool == .text {
            let item = NSMenuItem(title: L10n.text("字体"), action: nil, keyEquivalent: "")
            item.submenu = buildFontMenu()
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (index, title) in weightTitles.enumerated() {
            addItem("\(weightLabel) · \(title)", to: menu, action: #selector(selectWeight(_:)), tag: index,
                    selected: index == options?.weight)
        }
        if tool != .mosaic {
            menu.addItem(.separator())
            for ink in Ink.allCases {
                addItem(L10n.text("颜色 · \(ink.title)"), to: menu, action: #selector(selectInk(_:)), tag: ink.rawValue,
                        selected: ink == options?.ink)
            }
        }
        show(menu, by: sender)
    }

    @objc private func runUndo() { onUndo?() }
    @objc private func runOCR() { onOCR?() }
    @objc private func runAI() { onAI?() }
    @objc private func runInsert() { onInsert?() }
    @objc private func runCopy() { onCopy?() }
    @objc private func showOverflow(_ sender: NSButton) { onOverflow?(sender) }
}
