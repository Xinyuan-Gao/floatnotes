import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - 固定图片窗口

/// 被「钉」在屏幕上的截图。和笔记窗口一样永远置顶、跟到所有 Space，
/// 也可以拖到任意位置、自由缩放。
final class PinnedImagePanel: MeetingSensitivePanel {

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
        // 由内容视图在空白处发起原生拖动，以便既能拖窗口也能在浏览态点选标注。
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        minSize = NSSize(width: 90, height: 60)
        animationBehavior = .utilityWindow
        sharingType = Settings.shared.windowSharingType
        setAccessibilityLabel(L10n.text("固定图片"))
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

    override func close() {
        (contentView as? PinnedImageView)?.discardTextEdit()
        super.close()
    }
}

/// 图片本体。按比例缩放填满窗口，外面留一点边当相框。
final class PinnedImageView: NSView {

    private let image: NSImage
    private let original: CGImage?
    let multimodalID = UUID()
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?

    private let inset: CGFloat = 1
    private var closeButton: NSButton?
    private var toolbar: PinnedImageToolbar?
    private var selectedTool: PinnedAnnotation.Tool?
    private var annotations: [PinnedAnnotation] = [] {
        didSet { imageRevision = UUID() }
    }
    private var imageRevision = UUID()
    private var preservedRevision: UUID?
    var hasUnpreservedResult: Bool { preservedRevision != imageRevision || textSession != nil || draft != nil }
    private var selectedIndex: Int?
    private var draft: PinnedAnnotation?
    private var editDrag: EditDrag?
    private var textSession: TextSession?
    private var history: [UndoStep] = []
    private var isWorking = false
    private var hovering = false
    private var hoverArea: NSTrackingArea?
    private var textClickMonitor: Any?
    private var externalTextClickMonitor: Any?

    private struct EditDrag {
        let index: Int
        let before: PinnedAnnotation
        let start: CGPoint
        let handle: (kind: PinnedAnnotationHandle, point: CGPoint)?
        var hasMoved = false
    }

    private struct TextSession {
        let editor: PinnedTextEditor
        let container: NSScrollView
        let index: Int?
        let anchor: CGPoint
        var options: PinnedAnnotation.Options
    }

    private enum UndoStep {
        case remove(Int)
        case insert(Int, PinnedAnnotation)
        case replace(Int, PinnedAnnotation)
    }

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
        let toolbar = PinnedImageToolbar()
        toolbar.onTool = { [weak self] tool in self?.chooseTool(tool) }
        toolbar.onOptions = { [weak self] options in self?.applyOptions(options) }
        toolbar.onUndo = { [weak self] in self?.undoAnnotation() }
        toolbar.onOCR = { [weak self] in self?.recognizeAndCopy() }
        toolbar.onAI = { [weak self] in self?.askAI() }
        toolbar.onInsert = { [weak self] in self?.insertInNote() }
        toolbar.onCopy = { [weak self] in self?.copy(nil) }
        toolbar.onOverflow = { [weak self] button in self?.showActions(button) }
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
        b.toolTip = L10n.text("关闭（也可以按 Esc 或 ⌘W）")
        b.setAccessibilityLabel(L10n.text("关闭固定图片"))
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
        updateToolbarVisibility()
    }

    /// 自检用：✕ 按钮现在是否露着
    var isCloseButtonVisible: Bool { closeButton?.isHidden == false }

    /// 自检用：模拟鼠标移进 / 移出。
    /// 直接调 mouseEntered 需要造一个 NSEvent，没必要 —— 这里只验「悬停 → ✕ 出现」这条线。
    func simulateHover(_ hovering: Bool) { setHovering(hovering) }

    override func keyDown(with event: NSEvent) {
        if handleEditingKey(event) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The first responder and standard Edit menu own all text commands.
        guard textSession == nil else { return false }
        if handleEditingKey(event) { return true }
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
    override var mouseDownCanMoveWindow: Bool { selectedTool == nil && selectedIndex == nil && textSession == nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        toolbar?.layout(in: bounds)
        layoutTextEditor(refreshStyle: true)
    }

    private var imagePixelSize: CGSize {
        guard let original else { return image.size }
        return CGSize(width: original.width, height: original.height)
    }

    private var imageRect: CGRect {
        let box = bounds.insetBy(dx: inset, dy: inset)
        let size = imagePixelSize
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
            for (index, annotation) in annotations.enumerated() where index != textSession?.index {
                annotation.draw(in: target, context: ctx)
            }
            draft?.draw(in: target, context: ctx)
            if let selectedIndex, textSession == nil {
                drawSelection(annotations[selectedIndex], in: target, context: ctx)
            }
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
        if textSession != nil {
            finishText(commit: true)
            return
        }
        let location = convert(event.locationInWindow, from: nil)
        let target = imageRect
        window?.makeFirstResponder(self)

        if let index = selectedIndex, let handle = annotations[index].selectionHandles(in: target)
            .first(where: { hypot($0.point.x - location.x, $0.point.y - location.y) <= 7 }) {
            beginEditingDrag(index, point: location, handle: handle)
            return
        }
        if target.contains(location), let index = annotations.indices.reversed()
            .first(where: { annotations[$0].hitForSelection(location, in: target) }) {
            setSelection(index)
            if event.clickCount >= 2, annotations[index].tool == .text, let anchor = annotations[index].points.first {
                beginText(at: anchor, index: index)
            } else {
                beginEditingDrag(index, point: location, handle: nil)
            }
            return
        }

        let hadSelection = selectedIndex != nil
        setSelection(nil)
        guard let selectedTool else {
            if !hadSelection { window?.performDrag(with: event) }
            return
        }
        guard target.contains(location) else { return }
        if selectedTool == .text {
            beginText(at: normalized(location, in: target), index: nil)
        } else {
            draft = PinnedAnnotation(tool: selectedTool, options: preferredOptions(for: selectedTool),
                                     points: [normalized(location, in: target)])
            updateToolbarVisibility()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if editDrag != nil {
            updateEditingDrag(with: event)
        } else if draft != nil {
            extendDraft(with: event)
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let started = editDrag {
            if started.hasMoved { updateEditingDrag(with: event) }
            if let drag = editDrag, drag.hasMoved,
               annotations[drag.index].points != drag.before.points {
                remember(.replace(drag.index, undoValue(of: drag.before)))
            }
            editDrag = nil
        } else if draft != nil {
            extendDraft(with: event)
            if let draft, draft.isDrawable { addAnnotation(draft) }
            draft = nil
        } else {
            super.mouseUp(with: event)
            return
        }
        updateToolbarVisibility()
        updateToolbar()
        needsDisplay = true
    }

    private func beginEditingDrag(_ index: Int, point: CGPoint,
                                  handle: (kind: PinnedAnnotationHandle, point: CGPoint)?) {
        editDrag = EditDrag(index: index, before: annotations[index], start: point, handle: handle)
    }

    private func updateEditingDrag(with event: NSEvent) {
        let target = imageRect
        guard var drag = editDrag, !target.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        let dx = location.x - drag.start.x, dy = location.y - drag.start.y
        guard drag.hasMoved || hypot(dx, dy) >= 2 else { return }
        drag.hasMoved = true
        editDrag = drag
        var annotation: PinnedAnnotation
        if let handle = drag.handle {
            let adjusted = normalized(CGPoint(x: handle.point.x + dx, y: handle.point.y + dy), in: target)
            annotation = drag.before.resizing(handle.kind, to: adjusted, in: target)
        } else {
            annotation = drag.before.moving(by: CGPoint(x: dx / target.width, y: dy / target.height), in: target)
        }
        guard annotation.points != annotations[drag.index].points else { return }
        if let original { annotation.prepareMosaic(from: original) }
        annotations[drag.index] = annotation
        updateToolbarVisibility()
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

    private var activeTool: PinnedAnnotation.Tool? {
        if textSession != nil { return .text }
        if let selectedIndex { return annotations[selectedIndex].tool }
        return selectedTool
    }

    private func chooseTool(_ tool: PinnedAnnotation.Tool) {
        guard original != nil else { return }
        if let editor = textSession?.editor, tool == .text {
            window?.makeFirstResponder(editor)
            return
        }
        finishText(commit: true)
        setTool(activeTool == tool ? nil : tool)
    }

    @objc private func chooseToolFromMenu(_ sender: NSMenuItem) {
        guard let tool = PinnedAnnotation.Tool(rawValue: sender.tag) else { return }
        chooseTool(tool)
    }

    private func setTool(_ tool: PinnedAnnotation.Tool?) {
        cancelPointerGesture()
        selectedTool = tool
        setSelection(nil)
        window?.makeFirstResponder(self)
        updateToolbarVisibility()
    }

    func cancelOrClose() {
        cancelPointerGesture()
        if textSession?.editor.hasMarkedText() == true {
            return
        } else if textSession != nil {
            finishText(commit: false)
        } else if selectedIndex != nil {
            setSelection(nil)
        } else if selectedTool != nil {
            setTool(nil)
        } else {
            onClose?()
        }
    }

    private func setSelection(_ index: Int?) {
        selectedIndex = index
        window?.invalidateCursorRects(for: self)
        updateToolbar()
        needsDisplay = true
    }

    private func handleEditingKey(_ event: NSEvent) -> Bool {
        guard textSession == nil, event.type == .keyDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 53:
            cancelOrClose()
            return true
        case 51, 117:
            guard let selectedIndex else { return false }
            cancelPointerGesture()
            remember(.insert(selectedIndex, undoValue(of: annotations.remove(at: selectedIndex))))
            setSelection(nil)
            return true
        default:
            return false
        }
    }

    private func cancelPointerGesture() {
        guard editDrag != nil || draft != nil else { return }
        if let drag = editDrag { annotations[drag.index] = drag.before }
        editDrag = nil
        draft = nil
        updateToolbarVisibility()
        needsDisplay = true
    }

    private func remember(_ step: UndoStep) {
        if history.count == 60 { history.removeFirst() }
        history.append(step)
    }

    private func undoValue(of value: PinnedAnnotation) -> PinnedAnnotation {
        PinnedAnnotation(tool: value.tool, options: value.options, points: value.points, text: value.text)
    }

    private func addAnnotation(_ value: PinnedAnnotation) {
        remember(.remove(annotations.count))
        annotations.append(value)
    }

    @objc private func undoAnnotation() {
        if let editor = textSession?.editor {
            editor.undoManager?.undo()
            return
        }
        cancelPointerGesture()
        guard let step = history.popLast() else { return }
        switch step {
        case .remove(let index):
            annotations.remove(at: index)
            setSelection(nil)
        case .insert(let index, var value):
            if let original { value.prepareMosaic(from: original) }
            annotations.insert(value, at: index)
            setSelection(index)
        case .replace(let index, var value):
            if let original { value.prepareMosaic(from: original) }
            annotations[index] = value
            setSelection(index)
        }
    }

    private func drawSelection(_ annotation: PinnedAnnotation, in target: CGRect, context: CGContext) {
        let handles = annotation.selectionHandles(in: target)
        let accent = NSColor.systemBlue
        context.saveGState()
        context.setStrokeColor(accent.withAlphaComponent(0.8).cgColor)
        context.setLineWidth(1.2)
        if annotation.tool == .arrow, handles.count == 2 {
            context.move(to: handles[0].point)
            context.addLine(to: handles[1].point)
            context.strokePath()
        } else {
            context.stroke(annotation.bounds(in: target).insetBy(dx: -1.5, dy: -1.5))
        }
        context.setFillColor(NSColor.white.cgColor)
        context.setStrokeColor(accent.cgColor)
        for handle in handles {
            let square = CGRect(x: handle.point.x - 3.25, y: handle.point.y - 3.25, width: 6.5, height: 6.5)
            let path = CGPath(roundedRect: square, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            context.addPath(path)
            context.drawPath(using: .fillStroke)
        }
        context.restoreGState()
    }

    private func preferredOptions(for tool: PinnedAnnotation.Tool) -> PinnedAnnotation.Options {
        var options = PinnedAnnotation.Options(tool: tool, sourceSize: imagePixelSize)
        let key = "pinnedAnnotationOptions.\(tool.rawValue)"
        let values = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        if let index = values["style"] as? Int, tool.styles.indices.contains(index) {
            options.style = tool.styles[index]
        }
        if let weight = values["weight"] as? Int, (0..<(tool == .text ? 4 : 3)).contains(weight) {
            options.weight = weight
        }
        if let index = values["ink"] as? Int, let ink = PinnedAnnotation.Ink(rawValue: index) { options.ink = ink }
        if let family = values["fontFamily"] as? String { options.fontFamily = family }
        return options
    }

    private func applyOptions(_ options: PinnedAnnotation.Options) {
        guard let tool = activeTool, let style = tool.styles.firstIndex(of: options.style) else { return }
        UserDefaults.standard.set(["style": style, "weight": options.weight, "ink": options.ink.rawValue, "fontFamily": options.fontFamily],
                                  forKey: "pinnedAnnotationOptions.\(tool.rawValue)")
        if let editor = textSession?.editor {
            textSession?.options = options
            layoutTextEditor(refreshStyle: true)
            window?.makeFirstResponder(editor)
        } else if let selectedIndex, annotations[selectedIndex].options != options {
            remember(.replace(selectedIndex, undoValue(of: annotations[selectedIndex])))
            annotations[selectedIndex].options = options
            if let original { annotations[selectedIndex].prepareMosaic(from: original) }
            needsDisplay = true
        }
        updateToolbar()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let cursor: NSCursor = selectedTool == .text ? .iBeam : (selectedTool == nil ? .openHand : .crosshair)
        addCursorRect(bounds, cursor: cursor)
    }

    fileprivate func updateToolbar() {
        let options = textSession?.options ?? selectedIndex.map { annotations[$0].options }
            ?? activeTool.map { preferredOptions(for: $0) }
        let canUndo = textSession.map { $0.editor.undoManager?.canUndo == true } ?? !history.isEmpty
        toolbar?.update(tool: activeTool, options: options, canUndo: canUndo, isWorking: isWorking,
                        aiEnabled: Settings.shared.aiEnabled)
    }

    private func updateToolbarVisibility() {
        toolbar?.isHidden = !(hovering || textSession != nil) || draft != nil || editDrag?.hasMoved == true
    }

    // MARK: 原位文字

    private func beginText(at anchor: CGPoint, index: Int?) {
        let existing = index.map { annotations[$0] }
        let editor = PinnedTextEditor(text: existing?.text ?? "")
        editor.setAccessibilityLabel(L10n.text("文字标注输入"))
        editor.onCommit = { [weak self] in self?.finishText(commit: true) }
        editor.onCancel = { [weak self] in self?.finishText(commit: false) }
        editor.onTextChange = { [weak self] in
            self?.layoutTextEditor()
            self?.updateToolbar()
        }

        let container = NSScrollView()
        container.borderType = .noBorder
        container.drawsBackground = false
        container.hasVerticalScroller = true
        container.scrollerStyle = .overlay
        container.autohidesScrollers = true
        container.documentView = editor
        let options = existing?.options ?? preferredOptions(for: .text)
        let editAnchor: CGPoint
        if index == nil {
            // Keep the empty editor on-image when the user starts near an edge.
            let target = imageRect
            editor.apply(options: options, imageRect: target)
            let size = editor.desiredSize(maxWidth: target.width, maxHeight: target.height)
            let point = PinnedAnnotation.viewPoint(anchor, in: target)
            editAnchor = normalized(CGPoint(x: min(point.x, target.maxX - size.width),
                                           y: max(point.y, target.minY + size.height)), in: target)
        } else {
            editAnchor = anchor
        }
        textSession = TextSession(editor: editor, container: container, index: index, anchor: editAnchor, options: options)
        addSubview(container, positioned: .below, relativeTo: toolbar)
        layoutTextEditor(refreshStyle: true)
        window?.makeKey()
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        watchForOutsideTextClicks()
        updateToolbar()
        updateToolbarVisibility()
        needsDisplay = true
    }

    private func layoutTextEditor(refreshStyle: Bool = false) {
        guard let session = textSession else { return }
        let target = imageRect
        guard !target.isEmpty else { return }
        if refreshStyle { session.editor.apply(options: session.options, imageRect: target) }
        let anchor = PinnedAnnotation.viewPoint(session.anchor, in: target)
        let width = max(1, target.maxX - anchor.x), height = max(1, anchor.y - target.minY)
        let measured = session.editor.desiredSize(maxWidth: width, maxHeight: .greatestFiniteMagnitude)
        let visibleHeight = min(height, measured.height)
        session.container.frame = CGRect(x: anchor.x, y: anchor.y - visibleHeight,
                                         width: measured.width, height: visibleHeight)
        session.editor.setFrameSize(measured)
    }

    private func watchForOutsideTextClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Property controls live in this window. Leaving the key window alone is not a submit.
        textClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, let window = event.window, window !== self.window { self.finishText(commit: true) }
            return event
        }
        externalTextClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.finishText(commit: true)
        }
    }

    private func stopWatchingTextClicks() {
        if let textClickMonitor { NSEvent.removeMonitor(textClickMonitor) }
        if let externalTextClickMonitor { NSEvent.removeMonitor(externalTextClickMonitor) }
        textClickMonitor = nil
        externalTextClickMonitor = nil
    }

    fileprivate func discardTextEdit() {
        finishText(commit: false)
    }

    private func finishText(commit: Bool) {
        guard let session = textSession else { return }
        if commit, session.editor.hasMarkedText() { session.editor.unmarkText() }
        let text = session.editor.string
        textSession = nil
        stopWatchingTextClicks()
        session.container.removeFromSuperview()
        if window?.isKeyWindow == true { window?.makeFirstResponder(self) }
        if commit, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let annotation = PinnedAnnotation(tool: .text, options: session.options, points: [session.anchor], text: text)
            if let index = session.index {
                let before = annotations[index]
                if before.text != text || before.options != session.options {
                    remember(.replace(index, undoValue(of: before)))
                    annotations[index] = annotation
                }
                setSelection(index)
            } else {
                addAnnotation(annotation)
                setSelection(annotations.count - 1)
            }
        }
        updateToolbar()
        updateToolbarVisibility()
        needsDisplay = true
    }

    // MARK: 复制、存储、识字和右键菜单

    private var compositedImage: CGImage? {
        original.flatMap { PinnedAnnotation.composite($0, annotations: annotations) }
    }

    @objc func copy(_ sender: Any?) {
        finishText(commit: true)
        if let composite = compositedImage {
            ScreenCapture.copyToPasteboard(NSImage(cgImage: composite, size: image.size))
        } else if original == nil {
            ScreenCapture.copyToPasteboard(image)
        } else {
            CaptureToast.shared.show(L10n.text("无法合成图片"), accent: .systemRed)
            return
        }
        CaptureToast.shared.show(L10n.text("截图已复制 · 可直接 ⌘V 粘进笔记"))
    }

    @objc private func saveAction() {
        finishText(commit: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "截图 \(Int(Date().timeIntervalSince1970)).png"
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runMeetingSensitiveModal() == .OK, let url = panel.url else { return }
        guard let composite = compositedImage,
              let png = NSBitmapImageRep(cgImage: composite).representation(using: .png, properties: [:]) else {
            CaptureToast.shared.show(L10n.text("无法合成图片"), accent: .systemRed)
            return
        }
        do {
            try png.write(to: url, options: .atomic)
            preservedRevision = imageRevision
            CaptureToast.shared.show(L10n.text("已存为 \(url.lastPathComponent)"))
        } catch {
            CaptureToast.shared.show(L10n.text("保存失败"), accent: .systemRed)
        }
    }

    @objc fileprivate func recognizeAndCopy() { recognize(.copy) }
    @objc private func recognizeAndAppend() { recognize(.appendToNote) }

    @objc private func askAI() {
        guard MeetingPrivacyShield.allowsSensitivePresentation, Settings.shared.aiEnabled else { return }
        guard let source = multimodalSnapshot() else {
            CaptureToast.shared.show(L10n.text("无法准备钉图，请重试"), accent: .systemRed)
            return
        }
        MainActor.assumeIsolated { MultimodalPanel.open(source: source, anchor: window?.frame) }
    }

    func multimodalSnapshot() -> MultimodalBatch.Source? {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return nil }
        finishText(commit: true)
        guard let original else { return nil }
        guard let composite = compositedImage else { return nil }
        let redactions = annotations.filter { $0.tool == .mosaic }
        let selection = redactions.isEmpty ? original : PinnedAnnotation.composite(original, annotations: redactions)
        let pixelFrame = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let text = annotations.enumerated().compactMap { index, annotation -> MultimodalBatch.Annotation? in
            let value = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard annotation.tool == .text, !value.isEmpty else { return nil }
            let physical = annotation.bounds(in: pixelFrame).intersection(pixelFrame)
            guard !physical.isNull, !physical.isEmpty,
                  !redactions.contains(where: { $0.bounds(in: pixelFrame).intersects(physical) }) else { return nil }
            let bounds = CGRect(x: physical.minX / pixelFrame.width, y: 1 - physical.maxY / pixelFrame.height,
                                width: physical.width / pixelFrame.width, height: physical.height / pixelFrame.height)
            return .init(id: "A\(index + 1)", text: value, bounds: bounds)
        }
        return .init(id: multimodalID, annotated: composite, selection: selection, annotations: text)
    }

    private func recognize(_ action: ImageOCR.Action) {
        guard !isWorking else { return }
        guard let original else {
            CaptureToast.shared.show(L10n.text("无法读取原始截图"), accent: .systemRed)
            return
        }
        updateWorking(true)
        ImageOCR.perform(on: original, action: action) { [weak self] in self?.updateWorking(false) }
    }

    @objc fileprivate func insertInNote() {
        guard !isWorking else { return }
        finishText(commit: true)
        guard let composite = compositedImage else {
            CaptureToast.shared.show(L10n.text("无法合成图片"), accent: .systemRed)
            return
        }
        updateWorking(true)
        ImageOCR.insertImage(composite) { [weak self] in self?.updateWorking(false) }
    }

    @objc private func saveAsDraft() {
        guard !isWorking else { return }
        finishText(commit: true)
        guard let composite = compositedImage else {
            CaptureToast.shared.show(L10n.text("无法合成图片"), accent: .systemRed)
            return
        }
        updateWorking(true)
        let version = imageRevision
        ImageOCR.saveTemporaryDraft(composite) { [weak self] saved in
            if saved { self?.preservedRevision = version }
            self?.updateWorking(false)
        }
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
        func add(_ title: String, symbol: String, action: Selector, key: String = "", enabled: Bool = true) {
            let item = NSMenuItem(title: title, symbol: symbol, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        for tool in PinnedAnnotation.Tool.allCases {
            let item = NSMenuItem(title: tool.title, symbol: tool.symbol, action: #selector(chooseToolFromMenu(_:)))
            item.tag = tool.rawValue
            item.state = activeTool == tool ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        add(L10n.text("撤销标注"), symbol: "arrow.uturn.backward", action: #selector(undoAnnotation), key: "z",
            enabled: !history.isEmpty)
        menu.addItem(.separator())
        add(L10n.text("识别文字并复制"), symbol: "text.viewfinder", action: #selector(recognizeAndCopy), key: "t",
            enabled: !isWorking)
        add(L10n.text("识别文字并存入笔记"), symbol: "doc.text", action: #selector(recognizeAndAppend), enabled: !isWorking)
        if Settings.shared.aiEnabled { add(L10n.text("问 AI"), symbol: "sparkles", action: #selector(askAI)) }
        add(L10n.text("保存为草稿…"), symbol: "square.and.pencil", action: #selector(saveAsDraft), enabled: !isWorking)
        add(L10n.text("存进笔记"), symbol: "tray.and.arrow.down", action: #selector(insertInNote), enabled: !isWorking)
        add(L10n.text("复制图片"), symbol: "doc.on.doc", action: #selector(copy(_:)), key: "c")
        add(L10n.text("存储为 PNG…"), symbol: "square.and.arrow.down", action: #selector(saveAction), key: "s")
        menu.addItem(.separator())
        add(L10n.text("关闭钉图"), symbol: "xmark", action: #selector(closeAction), key: "w")
        add(L10n.text("关闭全部固定图片"), symbol: "pin.slash", action: #selector(closeAllAction))
        return menu
    }

    @objc fileprivate func showActions(_ sender: NSButton) {
        buildMenu().popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: sender.bounds.maxY), in: sender)
    }

    @objc private func closeAction() { onClose?() }
    @objc private func closeAllAction() { onCloseAll?() }
}

// MARK: - 多重管理

final class PinnedImageManager {

    static let shared = PinnedImageManager()

    private var panels: [PinnedImagePanel] = []
    private var cascade = 0

    private init() {
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.applySettings()
        }
    }

    var count: Int { panels.count }
    var isEmpty: Bool { panels.isEmpty }
    var hasUnpreservedResults: Bool {
        panels.contains { ($0.contentView as? PinnedImageView)?.hasUnpreservedResult == true }
    }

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

    @MainActor
    var multimodalPinIDs: [UUID] {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return [] }
        return panels.compactMap { ($0.contentView as? PinnedImageView)?.multimodalID }
    }

    @MainActor
    func multimodalSnapshot(_ id: UUID) -> MultimodalBatch.Source? {
        panels.lazy.compactMap { $0.contentView as? PinnedImageView }
            .first(where: { $0.multimodalID == id })?.multimodalSnapshot()
    }

    @MainActor
    func reuseExistingPin() {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        guard !panels.isEmpty else {
            CaptureToast.shared.show(L10n.text("当前没有可复用的钉图，可导入本地图片"), accent: .systemOrange) {
                self.importImage()
            }
            return
        }
        if let panel = panels.last, panels.count == 1 { panel.orderFrontRegardless(); return }
        let choices = NSAlert()
        choices.messageText = L10n.text("选择已有钉图")
        choices.addButton(withTitle: L10n.text("显示"))
        choices.addButton(withTitle: L10n.text("取消"))
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
        let shown = panels
        picker.addItems(withTitles: shown.indices.map { L10n.text("第 \($0 + 1) 张钉图") })
        choices.accessoryView = picker
        guard choices.runMeetingSensitiveModal() == .alertFirstButtonReturn,
              shown.indices.contains(picker.indexOfSelectedItem) else { return }
        let selected = shown[picker.indexOfSelectedItem]
        if panels.contains(where: { $0 === selected }) { selected.orderFrontRegardless() }
    }

    @MainActor
    func importImage() {
        guard let pixels = Self.chooseLocalImage() else { return }
        pin(NSImage(cgImage: pixels, size: CGSize(width: pixels.width, height: pixels.height)), original: pixels)
    }

    @MainActor
    static func chooseLocalImage() -> CGImage? {
        guard let generation = MeetingPrivacyShield.presentationGeneration else { return nil }
        let panel = NSOpenPanel()
        panel.title = L10n.text("手动导入本地图片")
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runMeetingSensitiveModal() == .OK, let url = panel.url,
              MeetingPrivacyShield.presentationGeneration == generation else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 8192
              ] as CFDictionary) else {
            CaptureToast.shared.show(L10n.text("无法读取所选图片，请选用其他文件"), accent: .systemOrange)
            return nil
        }
        return image
    }

    private func applySettings() {
        let sharing = Settings.shared.windowSharingType
        for panel in panels {
            panel.sharingType = sharing
            (panel.contentView as? PinnedImageView)?.updateToolbar()
        }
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
