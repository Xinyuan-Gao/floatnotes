import AppKit

/// 窗口层级阶梯。默认 `.floating`；若实测盖不住全屏应用，逐级往上调。
enum PanelLevel: String, CaseIterable {
    case floating, statusBar, screenSaver

    var level: NSWindow.Level {
        switch self {
        case .floating:    return .floating      // 3
        case .statusBar:   return .statusBar     // 25
        case .screenSaver: return .screenSaver   // 1000
        }
    }

    var next: PanelLevel {
        let all = PanelLevel.allCases
        let i = all.firstIndex(of: self)!
        return all[min(i + 1, all.count - 1)]
    }
}

/// 笔记窗口支持单窗置顶、跨 Space，点击时不激活本 App。
final class NotePanel: MeetingSensitivePanel {

    enum AICommand: Int, CaseIterable {
        case summary, outline, checklist, question

        var title: String {
            switch self {
            case .summary: return L10n.text("生成全文摘要")
            case .outline: return L10n.text("整理结构大纲")
            case .checklist: return L10n.text("提取行动待办")
            case .question: return L10n.text("针对这篇笔记提问…")
            }
        }

        var prompt: String? {
            switch self {
            case .summary: return "生成全文摘要。概括主题、关键事实与结论，保持准确精炼。"
            case .outline: return "整理结构大纲。按主题和层级输出 Markdown 大纲，保留笔记的关键信息。"
            case .checklist: return "提取行动待办，每项以标准 Markdown 的 - [ ] 开头。只输出清单，不加代码围栏，不编造任务。"
            case .question: return nil
            }
        }
    }

    // 必须为 true，否则无法输入文字
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !isInEdgePage }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        var constrained = super.constrainFrameRect(frameRect, to: screen)
        // AppKit's titled-panel constraint otherwise pulls horizontal overflow back
        // even after the manager accepts it. The manager keeps a grabbable header
        // on release, restore and screen changes; retain AppKit's vertical behavior.
        constrained.origin.x = frameRect.minX
        return constrained
    }

    private(set) var isInEdgePage = false
    private(set) var hasEdgeTab = false
    private(set) var noteID: String
    var noteAppearanceIdentity: NoteAppearanceIdentity?
    private let header = NoteHeaderView(frame: .zero)
    private(set) var editorView: WebEditorView?
    private var renderedNoteAppearance: ResolvedNoteAppearance?
    private(set) var isFormatBarOpen = false
    var onAIRequest: ((AICommand, NSRect) -> Void)?
    var onRenameRequest: (() -> Void)?

    private static let expandedMinimum = NSSize(width: 280, height: 180)
    static let collapsedHeight: CGFloat = 30

    init(noteID: String, frame: NSRect, level: PanelLevel = .floating) {
        self.noteID = noteID
        let size = NSSize(width: max(frame.width, Self.expandedMinimum.width),
                          height: max(frame.height, Self.expandedMinimum.height))
        let initialFrame = NSRect(x: frame.minX, y: frame.maxY - size.height,
                                  width: size.width, height: size.height)
        super.init(
            contentRect: initialFrame,
            styleMask: [.nonactivatingPanel,        // ★ 点击不激活本 App（不打断阅读）
                        .titled,
                        .closable,
                        .resizable,
                        .fullSizeContentView,
                        .utilityWindow],
            backing: .buffered,
            defer: false
        )
        applyFloating(level: level)
        sharingType = Settings.shared.windowSharingType

        title = noteID
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        minSize = Self.expandedMinimum
        animationBehavior = .utilityWindow
        // The initializer accepts a content rect and AppKit fits it onto the screen.
        // Our caller supplies a validated outer frame, possibly partly offscreen.
        // Apply it explicitly so reopening neither pulls it inward nor adds border height.
        setFrame(initialFrame, display: false)
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true

        if let content = contentView {
            header.frame = NSRect(x: 0, y: content.bounds.height - Self.collapsedHeight,
                                  width: content.bounds.width, height: Self.collapsedHeight)
            header.autoresizingMask = [.width, .minYMargin]
            content.addSubview(header)
        }
        header.configure(for: self)
    }

    func attachEditor(_ editor: WebEditorView) {
        guard let content = contentView else { return }
        editorView?.removeFromSuperview()
        editorView = editor
        editor.frame = NSRect(x: 0, y: 0, width: content.bounds.width,
                              height: max(0, content.bounds.height - Self.collapsedHeight))
        editor.autoresizingMask = [.width, .height]
        editor.isHidden = isCollapsed
        content.addSubview(editor, positioned: .below, relativeTo: header)
        initialFirstResponder = editor.webView
        editor.setFormatBarVisible(isFormatBarOpen && !isCollapsed)
        if let renderedNoteAppearance { editor.renderNoteAppearance(renderedNoteAppearance) }
    }

    func updateNoteID(_ id: String) {
        noteID = id
        MeetingPrivacyShield.shared.updateSensitiveTitle(id, for: self)
        header.updateTitle(id)
    }

    func setFormatBarOpen(_ open: Bool) {
        guard !isCollapsed, open != isFormatBarOpen else { return }
        isFormatBarOpen = open
        editorView?.setFormatBarVisible(open)
        header.updateControls()
    }

    func toggleFormatBar() { setFormatBarOpen(!isFormatBarOpen) }

    func updateAIControls() { header.updateAIControls() }

    func setHasEdgeTab(_ enabled: Bool) {
        guard enabled != hasEdgeTab else { return }
        hasEdgeTab = enabled
        header.updateControls()
    }

    func setEdgePage(_ enabled: Bool) {
        guard enabled != isInEdgePage else { return }
        isInEdgePage = enabled
        setPinnedOnTop(isPinnedOnTop)
        if enabled {
            applyFloating(level: .floating)
            // Prevent an old raised floating level from covering macOS edge surfaces.
            becomesKeyOnlyIfNeeded = true
        }
        header.updateControls()
    }

    func applyHeaderCollapseAction() {
        if isInEdgePage, EdgeTabs.shared.closeSidePage(self) { return }
        if hasEdgeTab, EdgeTabs.shared.reattach(self) { return }
        toggleCollapse()
    }

    override func sendEvent(_ event: NSEvent) {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        let contextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        if contextClick {
            let headerPoint = header.convert(event.locationInWindow, from: nil)
            if header.bounds.contains(headerPoint),
               showNoteActions(at: NSRect(origin: headerPoint, size: NSSize(width: 1, height: 1)),
                               in: header, event: event) { return }
            if !isCollapsed, let editorView, let webView = editorView.webView {
                let point = webView.convert(event.locationInWindow, from: nil)
                if editorView.canBeginBlankDrag(at: point),
                   showNoteActions(at: NSRect(origin: point, size: NSSize(width: 1, height: 1)),
                                   in: webView, event: event) { return }
            }
        }
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if editorView?.dismissFormatMenuIfOpen() == true { return }
            if isInEdgePage, isKeyWindow,
               (firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
               EdgeTabs.shared.closeSidePage(self) { return }
        }
        if isInEdgePage, !isKeyWindow, event.type == .leftMouseDown, !contextClick,
           let editorView, editorView.bounds.contains(editorView.convert(event.locationInWindow, from: nil)) {
            makeKey()
        }
        super.sendEvent(event)
    }

    @discardableResult
    func showNoteActions(at rect: NSRect, in anchor: NSView, event: NSEvent? = nil) -> Bool {
        guard MeetingPrivacyShield.allowsSensitivePresentation, let identity = noteAppearanceIdentity else { return false }
        let menu = NoteActionRouter.shared.menu(for: identity, title: noteID, source: .panel,
                                                anchor: anchor, rect: rect)
        if let event {
            NSMenu.popUpContextMenu(menu, with: event, for: anchor)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY), in: anchor)
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if editorView?.dismissFormatMenuIfOpen() != true { super.cancelOperation(sender) }
    }

    @discardableResult
    func renderNoteAppearance(_ resolved: ResolvedNoteAppearance) -> Bool {
        let previous = renderedNoteAppearance
        guard resolved != previous else { return false }
        renderedNoteAppearance = resolved
        if previous == nil {
            // The window and its controls stay at full alpha. Only the paper behind the editor can fade.
            isOpaque = false
            backgroundColor = .clear
        }
        if previous?.theme != resolved.theme {
            appearance = NSAppearance(named: resolved.isDark ? .darkAqua : .aqua)
        }
        if previous?.paperColorHex != resolved.paperColorHex {
            header.paperColor = resolved.paperColor
        }
        editorView?.renderNoteAppearance(resolved)
        return true
    }

    /// 置顶行为集中在这里，方便 M0 阶段逐项验证 / 调整
    func applyFloating(level: PanelLevel) {
        self.level = isInEdgePage ? .floating : level.level
        collectionBehavior = [
            .canJoinAllSpaces,      // 所有桌面都出现
            .fullScreenAuxiliary,   // ★ 能浮在别的 App 的全屏 Space 之上
            .stationary             // 切 Space 时不跟着滑动
        ]
        isFloatingPanel = true
        hidesOnDeactivate = false   // ★ 切走 App 不消失
        becomesKeyOnlyIfNeeded = isInEdgePage
    }

    /// 折叠时保留展开尺寸，若移动了细栏则沿用其当前左上角。
    private var expandedFrame: NSRect?
    private var expandedMaximumSize: NSSize?
    private(set) var isCollapsed = false

    var frameForPersistence: NSRect {
        guard isCollapsed, let saved = expandedFrame else { return frame }
        return NSRect(x: frame.minX, y: frame.maxY - saved.height,
                      width: saved.width, height: saved.height)
    }

    /// 设置收起状态（幂等，可重复调用）
    func setCollapsed(_ collapsed: Bool) {
        guard collapsed != isCollapsed else { return }
        NoteWindowManager.shared.cancelFrameInteraction(for: self)

        if collapsed {
            let expanded = frame
            expandedFrame = expanded
            expandedMaximumSize = maxSize
            isCollapsed = true
            editorView?.setFormatBarVisible(false)
            editorView?.isHidden = true
            minSize = NSSize(width: 160, height: Self.collapsedHeight)
            maxSize = NSSize(width: maxSize.width, height: Self.collapsedHeight)
            let bar = NSRect(x: expanded.minX, y: expanded.maxY - Self.collapsedHeight,
                             width: expanded.width, height: Self.collapsedHeight)
            setFrame(bar, display: true)
        } else {
            let saved = frameForPersistence
            isCollapsed = false
            if let expandedMaximumSize { maxSize = expandedMaximumSize }
            minSize = Self.expandedMinimum
            setFrame(saved, display: true)
            expandedFrame = nil
            expandedMaximumSize = nil
            editorView?.isHidden = false
            editorView?.setFormatBarVisible(isFormatBarOpen)
        }
        header.updateControls()
    }

    func toggleCollapse() { setCollapsed(!isCollapsed) }

    /// 每笔记独立置顶开关：关掉后就是普通窗口，会被别的窗口遮挡
    private(set) var isPinnedOnTop = true

    func setPinnedOnTop(_ pinned: Bool) {
        isPinnedOnTop = pinned
        if pinned || isInEdgePage {
            applyFloating(level: Settings.shared.panelLevel)
        } else {
            level = .normal
            collectionBehavior = [.fullScreenAuxiliary]
            isFloatingPanel = false
            becomesKeyOnlyIfNeeded = false
        }
        header.updateControls()
    }
}

private final class NoteHeaderView: NSView {
    private weak var panel: NotePanel?
    private let titleLabel = NSTextField(labelWithString: "")
    private let aiButton = NoteHeaderButton()
    private let formatBarButton = FormatBarButton()
    private let pinButton = NoteHeaderButton()
    private let collapseButton = NoteHeaderButton()
    private let actionsButton = NoteHeaderButton()

    func configure(for panel: NotePanel) {
        self.panel = panel
        updateTitle(panel.noteID)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setAccessibilityIdentifier("FloatNotesNoteTitle")
        addSubview(titleLabel)

        aiButton.target = self
        aiButton.action = #selector(showNoteAI(_:))
        aiButton.refusesFirstResponder = true
        aiButton.setSymbol("sparkles", label: L10n.text("全文 AI 助手"), pointSize: 12)
        aiButton.setAccessibilityIdentifier("NoteFullAI")
        aiButton.contentTintColor = .controlAccentColor
        formatBarButton.target = self
        formatBarButton.action = #selector(toggleFormatBar)
        formatBarButton.setButtonType(.toggle)
        formatBarButton.refusesFirstResponder = true
        formatBarButton.setSymbol("textformat", label: L10n.text("字样与格式栏"), pointSize: 13)
        pinButton.target = self
        pinButton.action = #selector(togglePin)
        pinButton.setButtonType(.toggle)
        collapseButton.target = self
        collapseButton.action = #selector(toggleCollapse)
        actionsButton.target = self
        actionsButton.action = #selector(showActions(_:))
        actionsButton.refusesFirstResponder = true
        actionsButton.setSymbol("ellipsis", label: L10n.text("笔记操作"))
        actionsButton.setAccessibilityIdentifier("NoteActions")
        for button in [aiButton, formatBarButton, pinButton, actionsButton, collapseButton] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            addSubview(button)
        }
        updateControls()
    }

    func updateTitle(_ title: String) {
        titleLabel.stringValue = title
        titleLabel.toolTip = L10n.text("\(title)\n双击重命名")
        needsLayout = true
    }

    func updateControls() {
        guard let panel else { return }
        let pinned = panel.isPinnedOnTop
        let collapsed = panel.isCollapsed
        updateAIControls()
        formatBarButton.state = panel.isFormatBarOpen && !collapsed ? .on : .off
        formatBarButton.isEnabled = !collapsed
        formatBarButton.updateTint()
        formatBarButton.needsDisplay = true
        pinButton.isHidden = panel.isInEdgePage
        pinButton.setSymbol(pinned ? "pin.fill" : "pin", label: pinned ? L10n.text("取消置顶") : L10n.text("置顶"))
        pinButton.state = pinned ? .on : .off
        pinButton.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        if panel.hasEdgeTab || panel.isInEdgePage {
            collapseButton.setSymbol("arrow.right.to.line", label: L10n.text("贴回侧边"))
        } else {
            collapseButton.setSymbol(collapsed ? "chevron.down" : "chevron.up",
                                     label: collapsed ? L10n.text("展开笔记") : L10n.text("收起笔记"))
        }
        collapseButton.contentTintColor = .secondaryLabelColor
    }

    func updateAIControls() {
        let hidden = panel?.isCollapsed != false || !Settings.shared.aiEnabled
        guard aiButton.isHidden != hidden else { return }
        aiButton.isHidden = hidden
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let trailing: CGFloat = 5
        let buttonWidth: CGFloat = 26
        let height: CGFloat = 24
        let y = (bounds.height - height) / 2
        collapseButton.frame = NSRect(x: bounds.width - trailing - buttonWidth, y: y,
                                      width: buttonWidth, height: height)
        actionsButton.frame = collapseButton.frame.offsetBy(dx: -buttonWidth, dy: 0)
        pinButton.frame = actionsButton.frame.offsetBy(dx: -buttonWidth, dy: 0)
        let formatWidth: CGFloat = 32
        formatBarButton.frame = NSRect(x: pinButton.frame.minX - formatWidth - 2, y: y,
                                       width: formatWidth, height: height)
        aiButton.frame = NSRect(x: formatBarButton.frame.minX - buttonWidth - 2, y: y,
                                width: buttonWidth, height: height)
        let leading: CGFloat = 33      // 给系统关闭按钮留出空间
        let firstButtonX = aiButton.isHidden ? formatBarButton.frame.minX : aiButton.frame.minX
        let titleWidth = min(titleLabel.intrinsicContentSize.width, max(0, firstButtonX - leading - 6))
        titleLabel.frame = NSRect(x: leading, y: (bounds.height - 16) / 2,
                                  width: titleWidth, height: 16)
    }

    var paperColor: NSColor = .windowBackgroundColor {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        paperColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width,
               height: 1 / (window?.backingScaleFactor ?? 1)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === titleLabel ? self : hit
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let panel else { return }
        if event.clickCount == 2 {
            if titleLabel.frame.contains(convert(event.locationInWindow, from: nil)),
               let rename = panel.onRenameRequest {
                rename()
            } else {
                panel.toggleCollapse()
            }
        } else if event.clickCount == 1 {
            NoteWindowManager.shared.beginFrameMove(panel, source: .titlebar, at: NSEvent.mouseLocation)
        }
    }

    @objc private func togglePin() {
        guard let panel else { return }
        panel.setPinnedOnTop(!panel.isPinnedOnTop)
    }

    @objc private func toggleCollapse() { panel?.applyHeaderCollapseAction() }

    @objc private func toggleFormatBar() { panel?.toggleFormatBar() }

    @objc private func showActions(_ sender: NSButton) {
        panel?.showNoteActions(at: sender.bounds, in: sender)
    }

    @objc private func showNoteAI(_ sender: NSButton) {
        guard let panel, !panel.isCollapsed, Settings.shared.aiEnabled else { return }
        let menu = NSMenu()
        for command in NotePanel.AICommand.allCases {
            let item = menu.addItem(withTitle: command.title, action: #selector(askNoteAI(_:)), keyEquivalent: "")
            item.tag = command.rawValue
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: sender.bounds.minY), in: sender)
    }

    @objc private func askNoteAI(_ item: NSMenuItem) {
        guard let panel, let command = NotePanel.AICommand(rawValue: item.tag) else { return }
        let anchor = panel.convertToScreen(aiButton.convert(aiButton.bounds, to: nil))
        panel.onAIRequest?(command, anchor)
    }
}

private class NoteHeaderButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSymbol(_ name: String, label: String, pointSize: CGFloat = 11) {
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        image = symbol
        alternateImage = symbol
        toolTip = label
        setAccessibilityLabel(label)
    }
}

private final class FormatBarButton: NoteHeaderButton {
    private var hoverArea: NSTrackingArea?
    private var isHovered = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if isEnabled && (state == .on || isHovered) {
            let fill: NSColor
            if state == .on {
                fill = isDark
                    ? NSColor(srgbRed: 76/255, green: 139/255, blue: 245/255, alpha: 0.24)
                    : NSColor(srgbRed: 230/255, green: 240/255, blue: 1, alpha: 1)
            } else {
                fill = NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.09 : 0.06)
            }
            fill.setFill()
            let rect = bounds.insetBy(dx: 1, dy: 1)
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }

    func updateTint() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        contentTintColor = state == .on
            ? (isDark ? NSColor(srgbRed: 139/255, green: 184/255, blue: 1, alpha: 1)
                      : NSColor(srgbRed: 22/255, green: 93/255, blue: 1, alpha: 1))
            : .labelColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
        needsDisplay = true
    }
}

/// 悬浮球：屏幕上那个"按钮"。无边框、置顶、可拖动、点击弹菜单。
final class FloatingBallPanel: MeetingSensitivePanel {
    override var canBecomeKey: Bool { false }   // 悬浮球不需要键盘
    override var canBecomeMain: Bool { false }

    static let ballSize: CGFloat = 52

    init(origin: NSPoint) {
        super.init(
            contentRect: NSRect(origin: origin,
                                size: NSSize(width: Self.ballSize, height: Self.ballSize)),
            styleMask: [.nonactivatingPanel, .borderless],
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
        sharingType = Settings.shared.windowSharingType
        // ★ 必须关掉：AppKit 自带的「拖背景移动窗口」会和下面手写的拖动同时生效，
        //   两个机制一起移动窗口，手感就是抖的、跟不上的。
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
    }
}

/// 悬浮球内容视图。
///
/// 拖动全程由这里接管，用**全局鼠标坐标做绝对定位**而不是逐帧累加增量 ——
/// 增量算法是自引用的（窗口一移动，光标在窗口内的坐标就跟着变），会产生滞后和抖动。
final class FloatingBallView: NSView {

    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onManualPlacement: (() -> Void)?

    private static let artwork = Bundle.main.url(forResource: "FloatingBall", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    /// 可注入，便于自检时模拟鼠标轨迹
    var mouseLocationProvider: () -> NSPoint = { NSEvent.mouseLocation }

    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var didDrag = false
    private(set) var isDragging = false
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var singleClickTimer: Timer?

    var artworkRect: NSRect {
        let inset: CGFloat = isDragging ? 2.0 : (isHovered ? 3.2 : 4.5)
        return bounds.insetBy(dx: inset, dy: inset)
    }

    /// 靠近屏幕左右边缘多少距离内才磁吸
    static let snapThreshold: CGFloat = 56
    /// 吸附后离边缘留多少
    static let snapMargin: CGFloat = 12

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        let imageRect = artworkRect
        let circle = NSBezierPath(ovalIn: imageRect)
        if let artwork = Self.artwork {
            // 窗口阴影由透明的 FloatingBallPanel 根据圆图轮廓生成。
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.imageInterpolation = .high
            circle.addClip()
            artwork.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
                         respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            drawFallback(in: circle)
        }

        if isHovered, !isDragging {
            NSColor.white.withAlphaComponent(0.06).setFill()
            circle.fill()
            NSColor.white.withAlphaComponent(0.24).setStroke()
            let rim = NSBezierPath(ovalIn: imageRect.insetBy(dx: 0.5, dy: 0.5))
            rim.lineWidth = 0.7
            rim.stroke()
        }
    }

    private func drawFallback(in path: NSBezierPath) {
        let baseAlpha: CGFloat = isDragging ? 1.0 : 0.96
        let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0.36, green: 0.44, blue: 0.98, alpha: baseAlpha),
            NSColor(calibratedRed: 0.55, green: 0.33, blue: 0.94, alpha: baseAlpha)
        ])
        gradient?.draw(in: path, angle: -90)

        NSColor.white.setStroke()
        let plus = NSBezierPath()
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let arm: CGFloat = isDragging ? 12 : 11
        plus.lineWidth = isDragging ? 2.9 : 2.6
        plus.lineCapStyle = .round
        plus.move(to: NSPoint(x: c.x - arm, y: c.y)); plus.line(to: NSPoint(x: c.x + arm, y: c.y))
        plus.move(to: NSPoint(x: c.x, y: c.y - arm)); plus.line(to: NSPoint(x: c.x, y: c.y + arm))
        plus.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect,
                                            .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    // MARK: 拖动与点击

    /// 明确告诉 AppKit：这个视图不该触发「拖背景移动窗口」
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 { cancelSingleClick() }
        dragStartMouse = mouseLocationProvider()
        dragStartOrigin = window?.frame.origin ?? .zero
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }

        let now = mouseLocationProvider()
        let dx = now.x - dragStartMouse.x
        let dy = now.y - dragStartMouse.y

        if !didDrag, abs(dx) > 2 || abs(dy) > 2 {
            cancelSingleClick()
            didDrag = true
            isDragging = true
            needsDisplay = true
        }
        guard didDrag else { return }

        // 绝对定位：起点 + 总位移。窗口怎么动都不会影响这个计算。
        window.setFrameOrigin(NSPoint(x: dragStartOrigin.x + dx,
                                      y: dragStartOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            needsDisplay = true
        }

        if didDrag {
            finishDrag(animated: true)
            onManualPlacement?()
            return
        }

        cancelSingleClick()
        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            // NSMenu 会接管后续鼠标事件，等系统双击阈值过去才打开菜单。
            singleClickTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval,
                                                    repeats: false) { [weak self] _ in
                guard let self else { return }
                self.singleClickTimer = nil
                if self.window?.isVisible == true { self.onClick?() }
            }
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        cancelSingleClick()
        onClick?()
    }

    private func cancelSingleClick() {
        singleClickTimer?.invalidate()
        singleClickTimer = nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    // MARK: 落点处理

    /// 松手后：先保证不跑出屏幕，然后**只在靠近左右边缘时**才磁吸。
    /// 停在屏幕中间就原地保留 —— 之前是无条件拉回边缘，所以横向根本摆不了。
    @discardableResult
    func finishDrag(animated: Bool) -> NSRect? {
        guard let window, let screen = window.screen ?? NSScreen.main else { return nil }
        let v = screen.visibleFrame
        var f = window.frame

        // 1) 不跑出屏幕
        let pad: CGFloat = 4
        f.origin.x = min(max(f.origin.x, v.minX + pad), v.maxX - f.width - pad)
        f.origin.y = min(max(f.origin.y, v.minY + pad), v.maxY - f.height - pad)

        // 2) 磁吸
        let distLeft = f.minX - v.minX
        let distRight = v.maxX - f.maxX
        if distLeft < Self.snapThreshold {
            f.origin.x = v.minX + Self.snapMargin
        } else if distRight < Self.snapThreshold {
            f.origin.x = v.maxX - f.width - Self.snapMargin
        }

        window.setFrame(f, display: true, animate: animated)
        UserDefaults.standard.set(NSStringFromRect(f), forKey: "ballFrame")
        return f
    }

    /// 把球移到设置里指定的那一侧（设置里点「移回边缘」时用）
    func applyEdge(animated: Bool) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let v = screen.visibleFrame
        var f = window.frame
        f.origin.x = Settings.shared.ballEdge == "left"
            ? v.minX + Self.snapMargin
            : v.maxX - f.width - Self.snapMargin
        f.origin.y = min(max(f.origin.y, v.minY + Self.snapMargin),
                         v.maxY - f.height - Self.snapMargin)
        window.setFrame(f, display: true, animate: animated)
        UserDefaults.standard.set(NSStringFromRect(f), forKey: "ballFrame")
    }

    /// 首次启动（没有存过位置）时放到默认那一侧
    func placeAtDefaultEdge() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let v = screen.visibleFrame
        var f = window.frame
        f.origin.x = Settings.shared.ballEdge == "left"
            ? v.minX + Self.snapMargin
            : v.maxX - f.width - Self.snapMargin
        if f.origin.y < v.minY || f.origin.y > v.maxY - f.height {
            f.origin.y = v.midY - f.height / 2
        }
        window.setFrame(f, display: false)
        UserDefaults.standard.set(NSStringFromRect(f), forKey: "ballFrame")
    }
}
