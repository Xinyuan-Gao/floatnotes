import AppKit

// MARK: - 固定图片窗口

/// 被「钉」在屏幕上的截图。和笔记窗口一样永远置顶、跟到所有 Space，
/// 也可以拖到任意位置、自由缩放。
final class PinnedImagePanel: NSPanel {

    override var canBecomeKey: Bool { true }     // 要能收 ⌘C
    override var canBecomeMain: Bool { true }

    let image: NSImage

    init(image: NSImage, frame: NSRect) {
        self.image = image
        super.init(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true     // 拖图片本体即可移动
        isReleasedWhenClosed = false
        minSize = NSSize(width: 90, height: 60)
        animationBehavior = .utilityWindow
        sharingType = Settings.shared.windowSharingType
        setAccessibilityLabel("固定图片")
    }

    /// 让窗口菜单里的「关闭 ⌘W」对固定图真的有效。
    ///
    /// NSWindow 默认的 performClose: 是去找关闭按钮；
    /// 这个面板是 .borderless，根本没有关闭按钮，于是它只会「哔」一声什么都不做 ——
    /// 表现为 ⌘W 按了没反应。这里直接接管，不绕那圈。
    override func performClose(_ sender: Any?) {
        if let view = contentView as? PinnedImageView {
            view.cancelOrClose()
        } else {
            close()
        }
    }

    /// ⌘W 走的是 performKeyEquivalent 这条路（主菜单的快捷键），
    /// 面板得能成为 key 才会被送到这里 —— canBecomeKey 已经是 true。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let view = contentView as? PinnedImageView, view.performKeyEquivalent(with: event) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// 图片本体。按比例缩放填满窗口，外面留一点边当相框。
final class PinnedImageView: NSView {

    private let image: NSImage
    private let original: CGImage?
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?

    private let inset: CGFloat = 1
    private var closeButton: NSButton?
    private var toolbar: PinnedImageToolbar?
    private var selectedTool: PinnedAnnotation.Tool?
    private var ink: PinnedAnnotation.Ink = .red
    private var annotations: [PinnedAnnotation] = []
    private var draft: PinnedAnnotation?
    private var isWorking = false
    private var hovering = false
    private var hoverArea: NSTrackingArea?

    init(image: NSImage, frame: NSRect, original: CGImage? = nil) {
        self.image = image
        // The NSImage's layout size is in points. Keep its backing pixels for OCR and export.
        self.original = original ?? image.representations.compactMap { $0 as? NSBitmapImageRep }
            .max { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }?.cgImage
            ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        setupCloseButton()
        let toolbar = PinnedImageToolbar(target: self)
        toolbar.isHidden = true
        addSubview(toolbar)
        self.toolbar = toolbar
        toolbar.layout(in: bounds)
        updateToolbar()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 鼠标移到图上时，左上角冒出一个 ✕。
    ///
    /// 之前唯一的关闭入口是「右键 → 关闭」，快捷键也没接 ——
    /// 用户根本不知道能关，只能右键翻菜单。
    /// 用真正的子视图而不是自己画+自己命中测试：子视图会先拿到点击，
    /// 所以点 ✕ 不会触发「按住背景拖窗口」，图片其他地方照旧可以按着拖。
    private func setupCloseButton() {
        let size: CGFloat = 18
        let b = PinnedImageButton(frame: NSRect(x: 6, y: bounds.height - size - 6,
                                               width: size, height: size))
        b.title = "✕"
        b.isBordered = false
        b.bezelStyle = .circular
        b.font = .systemFont(ofSize: 11, weight: .bold)
        b.contentTintColor = .white
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.55).cgColor
        b.layer?.cornerRadius = size / 2
        b.target = self
        b.action = #selector(closeAction)
        b.toolTip = "关闭（也可以按 Esc 或 ⌘W）"
        b.setAccessibilityLabel("关闭固定图片")
        b.isHidden = true
        // 窗口拉高拉矮时，✕ 得一直贴着上边
        b.autoresizingMask = [.minYMargin]
        addSubview(b)
        closeButton = b
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        // .activeAlways：App 不是前台时也要能感应悬停，
        // 否则从别的 App 截完图，鼠标移上去什么都不会出现
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    private func setHovering(_ hovering: Bool) {
        self.hovering = hovering
        closeButton?.isHidden = !hovering
        toolbar?.isHidden = !hovering || draft != nil
    }

    /// 自检用：✕ 按钮现在是否露着
    var isCloseButtonVisible: Bool { closeButton?.isHidden == false }

    /// 自检用：模拟鼠标移进 / 移出。
    /// 直接调 mouseEntered 需要造一个 NSEvent，没必要 —— 这里只验「悬停 → ✕ 出现」这条线。
    func simulateHover(_ hovering: Bool) { setHovering(hovering) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOrClose()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            cancelOrClose()
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w": cancelOrClose(); return true
        case "c": copy(nil); return true
        case "s": saveAction(); return true
        case "t": recognizeAndCopy(); return true
        case "z": undoAnnotation(); return true
        default: return false
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { selectedTool == nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        toolbar?.layout(in: bounds)
    }

    private var imageRect: CGRect {
        let box = bounds.insetBy(dx: inset, dy: inset)
        let size = image.size
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(box.width / size.width, box.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let box = bounds.insetBy(dx: inset, dy: inset)
        // 圆角白底（图片是透明 PNG 时也能看清边界）
        let path = CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        NSColor.white.setFill()
        ctx.fill(box)

        let target = imageRect
        if !target.isEmpty {
            ctx.interpolationQuality = .high
            if let original {
                ctx.draw(original, in: target)
            } else {
                image.draw(in: target)
            }
            for annotation in annotations { annotation.draw(in: target, context: ctx) }
            draft?.draw(in: target, context: ctx)
        }
        ctx.restoreGState()

        // 描边
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    // MARK: 标注

    override func mouseDown(with event: NSEvent) {
        guard let selectedTool else { super.mouseDown(with: event); return }
        let location = convert(event.locationInWindow, from: nil)
        let target = imageRect
        guard target.contains(location) else { return }
        window?.makeFirstResponder(self)
        draft = PinnedAnnotation(tool: selectedTool, color: ink, points: [normalized(location, in: target)])
        toolbar?.isHidden = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard draft != nil else { super.mouseDragged(with: event); return }
        extendDraft(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard draft != nil else { super.mouseUp(with: event); return }
        extendDraft(with: event)
        if let draft, draft.isDrawable { annotations.append(draft) }
        draft = nil
        toolbar?.isHidden = !hovering
        updateToolbar()
        needsDisplay = true
    }

    private func extendDraft(with event: NSEvent) {
        let target = imageRect
        guard !target.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        draft?.extend(to: normalized(location, in: target))
        if let original { draft?.prepareMosaic(from: original) }
        needsDisplay = true
    }

    private func normalized(_ point: NSPoint, in target: NSRect) -> CGPoint {
        CGPoint(x: min(1, max(0, (point.x - target.minX) / target.width)),
                y: min(1, max(0, (point.y - target.minY) / target.height)))
    }

    @objc fileprivate func chooseTool(_ sender: NSControl) {
        guard let tool = PinnedAnnotation.Tool(rawValue: sender.tag), original != nil else { return }
        setTool(selectedTool == tool ? nil : tool)
    }

    @objc private func chooseToolFromMenu(_ sender: NSMenuItem) {
        guard let tool = PinnedAnnotation.Tool(rawValue: sender.tag), original != nil else { return }
        setTool(selectedTool == tool ? nil : tool)
    }

    private func setTool(_ tool: PinnedAnnotation.Tool?) {
        selectedTool = tool
        draft = nil
        window?.isMovableByWindowBackground = tool == nil
        window?.invalidateCursorRects(for: self)
        window?.makeFirstResponder(self)
        toolbar?.isHidden = !hovering
        updateToolbar()
        needsDisplay = true
    }

    func cancelOrClose() {
        if selectedTool != nil {
            setTool(nil)
        } else {
            onClose?()
        }
    }

    @objc fileprivate func cycleInk() {
        ink = ink.next
        updateToolbar()
    }

    @objc fileprivate func undoAnnotation() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        updateToolbar()
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: selectedTool == nil ? .openHand : .crosshair)
    }

    private func updateToolbar() {
        toolbar?.update(tool: selectedTool, ink: ink, canUndo: !annotations.isEmpty, isWorking: isWorking)
    }

    // MARK: 复制、存储、识字和右键菜单

    private var compositedImage: CGImage? {
        original.flatMap { PinnedAnnotation.composite($0, annotations: annotations) }
    }

    @objc func copy(_ sender: Any?) {
        if let composite = compositedImage {
            ScreenCapture.copyToPasteboard(NSImage(cgImage: composite, size: image.size))
        } else if original == nil {
            ScreenCapture.copyToPasteboard(image)
        } else {
            CaptureToast.shared.show("无法合成图片", accent: .systemRed)
            return
        }
        CaptureToast.shared.show("截图已复制 · 可直接 ⌘V 粘进笔记")
    }

    @objc private func saveAction() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "截图 \(Int(Date().timeIntervalSince1970)).png"
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let composite = compositedImage,
              let png = NSBitmapImageRep(cgImage: composite).representation(using: .png, properties: [:]) else {
            CaptureToast.shared.show("无法合成图片", accent: .systemRed)
            return
        }
        do {
            try png.write(to: url, options: .atomic)
            CaptureToast.shared.show("已存为 \(url.lastPathComponent)")
        } catch {
            CaptureToast.shared.show("保存失败", accent: .systemRed)
        }
    }

    @objc fileprivate func recognizeAndCopy() { recognize(.copy) }
    @objc private func recognizeAndAppend() { recognize(.appendToNote) }

    private func recognize(_ action: ImageOCR.Action) {
        guard !isWorking else { return }
        guard let original else {
            CaptureToast.shared.show("无法读取原始截图", accent: .systemRed)
            return
        }
        updateWorking(true)
        ImageOCR.perform(on: original, action: action) { [weak self] in self?.updateWorking(false) }
    }

    @objc fileprivate func insertInNote() {
        guard !isWorking else { return }
        guard let composite = compositedImage else {
            CaptureToast.shared.show("无法合成图片", accent: .systemRed)
            return
        }
        updateWorking(true)
        ImageOCR.insertImage(composite) { [weak self] in self?.updateWorking(false) }
    }

    private func updateWorking(_ working: Bool) {
        isWorking = working
        updateToolbar()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        buildMenu()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        for tool in PinnedAnnotation.Tool.allCases {
            let item = NSMenuItem(title: tool.title, action: #selector(chooseToolFromMenu(_:)), keyEquivalent: "")
            item.tag = tool.rawValue
            item.state = selectedTool == tool ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        add("切换颜色 · \(ink.title)", action: #selector(cycleInk))
        add("撤销标注  ⌘Z", action: #selector(undoAnnotation), enabled: !annotations.isEmpty)
        menu.addItem(.separator())
        add("识别文字并复制  ⌘T", action: #selector(recognizeAndCopy), enabled: !isWorking)
        add("识别文字并存入笔记", action: #selector(recognizeAndAppend), enabled: !isWorking)
        add("存进笔记", action: #selector(insertInNote), enabled: !isWorking)
        add("复制图片  ⌘C", action: #selector(copy(_:)))
        add("存储为 PNG…  ⌘S", action: #selector(saveAction))
        menu.addItem(.separator())
        add("关闭钉图  ⌘W / Esc", action: #selector(closeAction))
        add("关闭全部固定图片", action: #selector(closeAllAction))
        return menu
    }

    @objc fileprivate func showActions(_ sender: NSButton) {
        buildMenu().popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: sender.bounds.maxY), in: sender)
    }

    @objc private func closeAction() { onClose?() }
    @objc private func closeAllAction() { onCloseAll?() }
}

private final class PinnedImageButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PinnedImageToolbar: NSVisualEffectView {
    private weak var owner: PinnedImageView?
    private var toolButtons: [NSButton] = []
    private var inkButton: NSButton!
    private var undoButton: NSButton!
    private var ocrButton: NSButton!
    private var insertButton: NSButton!
    private var copyButton: NSButton!
    private var overflowButton: NSButton!
    private let divider = NSBox()

    init(target: PinnedImageView) {
        super.init(frame: .zero)
        owner = target
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5

        for tool in PinnedAnnotation.Tool.allCases {
            let button = addButton(tool.symbol, tool.title, #selector(PinnedImageView.chooseTool(_:)))
            button.tag = tool.rawValue
            button.setButtonType(.toggle)
            toolButtons.append(button)
        }
        inkButton = addButton("circle.fill", "切换标注颜色", #selector(PinnedImageView.cycleInk))
        undoButton = addButton("arrow.uturn.backward", "撤销标注（⌘Z）", #selector(PinnedImageView.undoAnnotation))
        ocrButton = addButton("text.viewfinder", "OCR 识字（⌘T）", #selector(PinnedImageView.recognizeAndCopy))
        insertButton = addButton("plus.rectangle.on.rectangle", "存进笔记", #selector(PinnedImageView.insertInNote))
        copyButton = addButton("doc.on.doc", "复制图片（⌘C）", #selector(PinnedImageView.copy(_:)))
        overflowButton = addButton("ellipsis", "钉图工具", #selector(PinnedImageView.showActions(_:)))
        divider.boxType = .custom
        divider.fillColor = .separatorColor
        divider.borderWidth = 0
        addSubview(divider)
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.19)
                                   : NSColor.black.withAlphaComponent(0.15)).cgColor
    }

    private func addButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = PinnedImageButton(frame: .zero)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.font = .systemFont(ofSize: 11, weight: .medium)
        button.title = ""
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.target = owner
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
        addSubview(button)
        return button
    }

    func update(tool: PinnedAnnotation.Tool?, ink: PinnedAnnotation.Ink, canUndo: Bool, isWorking: Bool) {
        for (kind, button) in zip(PinnedAnnotation.Tool.allCases, toolButtons) {
            let active = kind == tool
            button.state = active ? .on : .off
            button.contentTintColor = active ? .systemBlue : .labelColor
            button.layer?.backgroundColor = active ? NSColor.systemBlue.withAlphaComponent(0.18).cgColor
                                                  : NSColor.clear.cgColor
        }
        inkButton.contentTintColor = ink.color
        let colorLabel = "切换标注颜色 · \(ink.title)"
        inkButton.toolTip = colorLabel
        inkButton.setAccessibilityLabel(colorLabel)
        undoButton.isEnabled = canUndo
        ocrButton.isEnabled = !isWorking
        insertButton.isEnabled = !isWorking
    }

    func layout(in bounds: CGRect) {
        let leading = toolButtons + [inkButton!, undoButton!]
        let trailing = [ocrButton!, insertButton!, copyButton!]
        let available = bounds.width - 12
        let expanded = available >= 353
        let singleRow = available >= 239
        let overflow = !singleRow && (available < 158 || bounds.height < 85)

        for button in leading + trailing { button.isHidden = overflow }
        overflowButton.isHidden = !overflow
        divider.isHidden = !singleRow || overflow
        if overflow {
            place(width: 38, height: 33, in: bounds)
            overflowButton.frame = CGRect(x: 6, y: 4, width: 26, height: 25)
            return
        }

        configure(ocrButton, label: expanded ? "OCR 识字" : "OCR")
        configure(insertButton, label: expanded || !singleRow ? "存进笔记" : "")
        configure(copyButton, label: expanded || !singleRow ? "复制" : "")
        let iconWidth: CGFloat = 23
        let leadingWidth = CGFloat(leading.count) * iconWidth
        let trailingWidths: [CGFloat] = expanded ? [82, 70, 51]
            : (singleRow ? [43, 23, 23] : [43, 66, 38])
        let trailingWidth = trailingWidths.reduce(0, +)
        let width = singleRow ? leadingWidth + trailingWidth + 12 : max(leadingWidth, trailingWidth) + 12
        place(width: width, height: singleRow ? 33 : 58, in: bounds)
        let firstX: CGFloat = singleRow ? 4 : (width - leadingWidth) / 2
        let firstY: CGFloat = singleRow ? 4 : 29
        for (index, button) in leading.enumerated() {
            button.frame = CGRect(x: firstX + CGFloat(index) * iconWidth, y: firstY, width: iconWidth, height: 25)
        }
        divider.frame = CGRect(x: firstX + leadingWidth + 1, y: 8, width: 1, height: 17)
        var nextX = singleRow ? firstX + leadingWidth + 4 : (width - trailingWidth) / 2
        for (button, buttonWidth) in zip(trailing, trailingWidths) {
            button.frame = CGRect(x: nextX, y: 4, width: buttonWidth, height: 25)
            nextX += buttonWidth
        }
    }

    private func configure(_ button: NSButton, label: String) {
        button.title = label
        button.imagePosition = label.isEmpty ? .imageOnly : .imageLeading
    }

    private func place(width: CGFloat, height: CGFloat, in bounds: CGRect) {
        frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: 6, width: width, height: height)
    }
}

// MARK: - 多重管理

final class PinnedImageManager {

    static let shared = PinnedImageManager()

    private var panels: [PinnedImagePanel] = []
    private var cascade = 0

    private init() {
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.applySharingType()
        }
    }

    var count: Int { panels.count }
    var isEmpty: Bool { panels.isEmpty }

    /// 钉一张图。`sourceRect` 是截图时框选的屏幕区域（Cocoa 全局坐标），
    /// 用来把图片摆在它旁边，方便对照。
    @discardableResult
    func pin(_ image: NSImage, sourceRect: NSRect? = nil, original: CGImage? = nil) -> PinnedImagePanel {
        let size = fittedSize(for: image)
        let origin = placement(for: size, sourceRect: sourceRect)
        let frame = NSRect(origin: origin, size: size)

        let panel = PinnedImagePanel(image: image, frame: frame)
        let view = PinnedImageView(image: image,
                                   frame: NSRect(origin: .zero, size: size), original: original)
        view.onClose = { [weak panel] in panel?.close() }
        view.onCloseAll = { [weak self] in self?.closeAll() }

        panel.contentView = view
        panels.append(panel)

        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(view)

        // 关掉时从列表里摘掉
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] note in
            guard let p = note.object as? PinnedImagePanel else { return }
            self?.panels.removeAll { $0 === p }
        }

        return panel
    }

    func closeAll() {
        let all = panels
        panels.removeAll()
        for p in all { p.close() }
    }

    func panel(at index: Int) -> PinnedImagePanel? {
        index >= 0 && index < panels.count ? panels[index] : nil
    }

    private func applySharingType() {
        let sharing = Settings.shared.windowSharingType
        for panel in panels { panel.sharingType = sharing }
    }

    // MARK: 尺寸与摆放

    /// 图片初始尺寸：**默认按原尺寸 1:1 显示**，只有超出屏幕才等比缩小。
    ///
    /// 之前是压到屏幕 45% —— 那样截出来的图会比实际小一圈，
    /// 对照原文时会觉得「图变了」。钉在屏幕上的意义就是它和原内容一模一样。
    private func fittedSize(for image: NSImage) -> NSSize {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let src = image.size
        guard src.width > 0, src.height > 0 else { return NSSize(width: 300, height: 200) }

        let maxW = screen.width * 0.86
        let maxH = screen.height * 0.86
        let scale = min(1, maxW / src.width, maxH / src.height)
        return NSSize(width: max(80, src.width * scale),
                      height: max(60, src.height * scale))
    }

    /// 摆放在截取区域旁边；放不下就错开叠放
    private func placement(for size: NSSize, sourceRect: NSRect?) -> NSPoint {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 12

        if let src = sourceRect {
            // 优先放到选取区域正下方
            let below = NSPoint(x: src.minX, y: src.minY - size.height - gap)
            if below.y >= screen.minY + 8, below.x + size.width <= screen.maxX {
                return below
            }
            // 其次放到右边
            let right = NSPoint(x: src.maxX + gap, y: src.maxY - size.height)
            if right.x + size.width <= screen.maxX,
               right.y >= screen.minY + 8, right.y + size.height <= screen.maxY {
                return right
            }
        }

        // 兜底：从右上角往下错开
        let step: CGFloat = 26
        let n = CGFloat(cascade % 8)
        cascade += 1
        let x = screen.maxX - size.width - 24 - n * step
        let y = screen.maxY - size.height - 24 - n * step
        return NSPoint(x: max(screen.minX + 8, x), y: max(screen.minY + 8, y))
    }

}
