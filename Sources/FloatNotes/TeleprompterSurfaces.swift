import AppKit

/// The card and prompt share this physical window. It never titles itself with source text.
@MainActor
final class TeleprompterPanel: NSPanel {
    private enum Content { case concealed, protection, testCard, local }
    private var content: Content = .concealed
    private var cards: [String] = []
    private var index = 0
    private var fontSize: CGFloat = 34
    private var alignment: NSTextAlignment = .left
    private weak var body: NSTextView?
    private weak var previousButton: NSButton?
    private weak var nextButton: NSButton?
    private weak var counter: NSTextField?
    private var mayRender: (() -> Bool)?
    private var onHide: (() -> Void)?
    private var onPrepare: (() -> Void)?
    private var onVerify: (() -> Void)?
    private var onEnd: (() -> Void)?

    override var canBecomeKey: Bool {
        content == .local || (content == .protection && (onPrepare != nil || onVerify != nil || onEnd != nil))
    }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        title = L10n.text("会议提词")
        setAccessibilityLabel(L10n.text("会议提词"))
        level = .floating
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }

    /// Keep the default near the top center without placing it in the camera cutout or menu bar.
    static func safeFrame(on screen: NSScreen) -> NSRect? {
        let area = visibleSafeArea(on: screen)
        let width = min(740, floor(area.width - 32))
        let height = min(330, floor(area.height * 0.38))
        guard width >= 400, height >= 185 else { return nil }
        return NSRect(x: floor(area.midX - width / 2), y: floor(area.maxY - height - 12),
                      width: width, height: height)
    }

    static func visibleSafeArea(on screen: NSScreen) -> NSRect {
        let insets = screen.safeAreaInsets
        let full = screen.frame
        let insetFrame = NSRect(x: full.minX + insets.left, y: full.minY + insets.bottom,
                                width: full.width - insets.left - insets.right,
                                height: full.height - insets.top - insets.bottom)
        return screen.visibleFrame.intersection(insetFrame)
    }

    var isShowingTestCard: Bool { content == .testCard && isVisible }

    func showProtection(message: String = L10n.text("请先核验单独窗口或标签页，或在未共享的副屏上提词。也可以在独立设备上查阅。"),
                        onPrepare: (() -> Void)? = nil, onVerify: (() -> Void)? = nil,
                        onEnd: (() -> Void)? = nil) {
        conceal()
        guard let screen = NSScreen.main ?? NSScreen.screens.first,
              let placement = Self.safeFrame(on: screen) else { return }
        content = .protection
        self.onPrepare = onPrepare
        self.onVerify = onVerify
        self.onEnd = onEnd
        let header = TeleprompterView.label(L10n.text("保护中"), size: 26, weight: .bold)
        header.setAccessibilityLabel(L10n.text("保护中"))
        let guidance = TeleprompterView.label(message, size: 15)
        var views: [NSView] = [header, guidance]
        var explanations = [guidance]
        if onPrepare != nil {
            let preparation = TeleprompterView.label(
                L10n.text("准备稿件时，内容会显示在本机桌面。请在停止共享和录制后准备，完成后再进行共享核验。"), size: 15
            )
            explanations.append(preparation)
            views.append(preparation)
            views.append(TeleprompterView.button(L10n.text("我已停止共享和录制 · 准备提词稿"), target: self,
                                                action: #selector(prepareManuscript)))
        }
        if onVerify != nil {
            views.append(TeleprompterView.button(L10n.text("重新核验共享…"), target: self, action: #selector(retryVerification)))
        }
        if onEnd != nil {
            views.append(TeleprompterView.button(L10n.text("已停止共享和录制 · 结束保护"), target: self, action: #selector(endProtection)))
        }
        let width = min(430, placement.width)
        let stack = TeleprompterView.column(views)
        contentView = TeleprompterView.surface(stack)
        for explanation in explanations {
            explanation.preferredMaxLayoutWidth = width - 40
            explanation.widthAnchor.constraint(equalToConstant: width - 40).isActive = true
        }
        let height = max(138, ceil(stack.fittingSize.height) + 40)
        setFrame(NSRect(x: floor(placement.midX - width / 2), y: placement.maxY - height,
                        width: width, height: height), display: false)
        orderFrontRegardless()
    }

    @objc private func prepareManuscript() { performProtectionAction(onPrepare) }
    @objc private func retryVerification() { performProtectionAction(onVerify) }
    @objc private func endProtection() { performProtectionAction(onEnd) }

    private func performProtectionAction(_ handler: (() -> Void)?) {
        guard content == .protection, let handler else { return }
        conceal()
        handler()
    }

    @discardableResult
    func showTestCard(frame requestedFrame: NSRect) -> Bool {
        conceal()
        guard NSScreen.screens.contains(where: { Self.visibleSafeArea(on: $0).contains(requestedFrame) })
        else { return false }
        let card = TeleprompterTestCard()
        contentView = card
        content = .testCard
        setFrame(requestedFrame, display: false)
        guard frame == requestedFrame else {
            conceal()
            return false
        }
        orderFrontRegardless()
        guard isShowingTestCard && frame == requestedFrame else {
            conceal()
            return false
        }
        return true
    }

    @discardableResult
    func showLocal(frame requestedFrame: NSRect, pathLabel: String, cards: [String],
                   mayRender: @escaping () -> Bool, onHide: @escaping () -> Void) -> Bool {
        // No content view is constructed until the window is still displaying the
        // exact verified card and the coordinator authorizes this presentation.
        guard isShowingTestCard, frame == requestedFrame, !cards.isEmpty, mayRender() else {
            conceal()
            return false
        }
        let windowID = windowNumber
        self.cards = cards
        self.mayRender = mayRender
        self.onHide = onHide
        index = 0
        content = .local
        contentView = makeLocalView(pathLabel: pathLabel)
        guard windowNumber == windowID, frame == requestedFrame, isVisible, refresh() else {
            conceal()
            return false
        }
        return true
    }

    /// Revoke both the displayed content and its accessibility objects before returning.
    func conceal() {
        orderOut(nil)
        content = .concealed
        body?.string = ""
        cards.removeAll()
        mayRender = nil
        onHide = nil
        onPrepare = nil
        onVerify = nil
        onEnd = nil
        contentView = nil
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey(event) { return }
        super.sendEvent(event)
    }

    @discardableResult
    func handleKey(_ event: NSEvent) -> Bool {
        guard content == .local, isKeyWindow,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 123, 126, 116: previous()
        case 124, 125, 121: next()
        case 53: hidePrompt()
        default: return false
        }
        return true
    }

    private func makeLocalView(pathLabel: String) -> NSView {
        let status = TeleprompterView.label(L10n.text("本地提词 · \(pathLabel)"), size: 17, weight: .semibold)
        let warning = TeleprompterView.label(L10n.text("切换共享前先隐藏，并重新核验。"), size: 13)
        let position = TeleprompterView.label("", size: 12, weight: .medium)
        counter = position

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: frame.width, height: 48))
        text.isEditable = false
        text.isSelectable = false
        text.allowsUndo = false
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 2, height: 4)
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.containerSize = NSSize(width: frame.width, height: .greatestFiniteMagnitude)
        text.setAccessibilityLabel(L10n.text("提词正文"))
        body = text

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = text
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        status.setContentHuggingPriority(.defaultHigh, for: .vertical)
        warning.setContentHuggingPriority(.defaultHigh, for: .vertical)

        let prior = TeleprompterView.button(L10n.text("上一条"), detail: L10n.text("上一条提词"), target: self, action: #selector(previous))
        let next = TeleprompterView.button(L10n.text("下一条"), detail: L10n.text("下一条提词"), target: self, action: #selector(next))
        previousButton = prior
        nextButton = next
        let smaller = TeleprompterView.button("A−", detail: L10n.text("缩小提词字号"), target: self, action: #selector(smaller))
        let larger = TeleprompterView.button("A+", detail: L10n.text("增大提词字号"), target: self, action: #selector(larger))
        let arrange = TeleprompterView.button(L10n.text("排列"), detail: L10n.text("在左对齐和居中之间切换"), target: self, action: #selector(toggleAlignment))
        let keyboard = TeleprompterView.button(L10n.text("键盘操作"), detail: L10n.text("使用方向键翻页，按 Esc 隐藏"), target: self, action: #selector(focusKeyboard))
        let hide = TeleprompterView.button(L10n.text("隐藏"), detail: L10n.text("隐藏提词并返回保护状态"), target: self, action: #selector(hidePrompt))
        let left = TeleprompterView.row([prior, next, position])
        let right = TeleprompterView.row([smaller, larger, arrange, keyboard, hide])
        let controls = frame.width >= 620 ? TeleprompterView.row([left, right]) : TeleprompterView.column([left, right], spacing: 4)
        let column = TeleprompterView.column([status, warning, scroll, controls], spacing: 7)
        let root = TeleprompterView.surface(column, margin: 13, fills: true)
        scroll.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return root
    }

    @discardableResult
    private func refresh() -> Bool {
        guard content == .local, let body, cards.indices.contains(index) else { return false }
        guard mayRender?() == true else {
            hidePrompt()
            return false
        }
        body.string = cards[index]
        body.font = .systemFont(ofSize: fontSize, weight: .medium)
        body.textColor = .white
        body.alignment = alignment
        body.scroll(NSPoint.zero)
        previousButton?.isEnabled = index > 0
        nextButton?.isEnabled = index < cards.count - 1
        counter?.stringValue = "\(index + 1) / \(cards.count)"
        return true
    }

    @objc private func previous() { index = max(0, index - 1); refresh() }
    @objc private func next() { index = min(cards.count - 1, index + 1); refresh() }
    @objc private func smaller() { fontSize = max(20, fontSize - 4); refresh() }
    @objc private func larger() { fontSize = min(68, fontSize + 4); refresh() }
    @objc private func toggleAlignment() { alignment = alignment == .left ? .center : .left; refresh() }
    @objc private func focusKeyboard() {
        guard mayRender?() == true else { hidePrompt(); return }
        makeKey()
    }

    @objc private func hidePrompt() {
        let handler = onHide
        conceal()
        handler?()
    }
}

/// A geometric marker with neutral text. Its hit area never changes when replaced by the prompt.
@MainActor
private final class TeleprompterTestCard: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        let label = TeleprompterView.label(L10n.text("共享核验测试卡"), size: 21, weight: .bold)
        label.setAccessibilityLabel(L10n.text("共享核验测试卡"))
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 17)
        ])
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("Unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let outline = NSBezierPath(rect: bounds.insetBy(dx: 5, dy: 5))
        outline.lineWidth = 5
        NSColor.white.setStroke()
        outline.stroke()
        let cell: CGFloat = min(50, bounds.height / 6)
        let x = bounds.midX - 2.5 * cell
        let y = bounds.midY - cell / 2 + 14
        for row in 0..<2 {
            for column in 0..<5 {
                let color: NSColor = (row + column).isMultiple(of: 2) ? .white : .systemCyan
                color.setFill()
                NSRect(x: x + CGFloat(column) * cell, y: y - CGFloat(row) * cell,
                       width: cell - 3, height: cell - 3).fill()
            }
        }
    }
}

@MainActor
final class TeleprompterVerificationPanel: NSPanel {
    enum Route { case windowOrTab, otherDisplay }
    struct Display {
        let id: UInt32
        let name: String
    }

    private let displays: [Display]
    private let selectedDisplayID: UInt32?
    private let onBegin: (Route, UInt32, UInt32?) -> Void
    private let onConfirm: (Bool, Bool) -> Void
    private let onCancel: () -> Void
    private weak var routePopup: NSPopUpButton?
    private weak var targetPopup: NSPopUpButton?
    private weak var sharedPopup: NSPopUpButton?
    private weak var sharedLabel: NSTextField?
    private weak var startButton: NSButton?
    private weak var liveCheck: NSButton?
    private weak var recordingCheck: NSButton?
    private weak var confirmButton: NSButton?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(displays: [Display], selectedDisplayID: UInt32?,
         onBegin: @escaping (Route, UInt32, UInt32?) -> Void,
         onConfirm: @escaping (Bool, Bool) -> Void, onCancel: @escaping () -> Void) {
        self.displays = displays
        self.selectedDisplayID = selectedDisplayID
        self.onBegin = onBegin
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        super.init(contentRect: NSRect(x: 0, y: 0, width: 510, height: 300),
                   styleMask: [.titled, .closable, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        title = L10n.text("共享核验")
        setAccessibilityLabel(L10n.text("共享核验"))
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        isMovable = false
        isMovableByWindowBackground = false
    }

    func showRoutes() {
        let route = NSPopUpButton(frame: .zero, pullsDown: false)
        route.addItems(withTitles: [L10n.text("选择共享方式"), L10n.text("单独窗口或标签页"), L10n.text("共享其他屏幕")])
        route.item(at: 2)?.isEnabled = displays.count > 1
        route.menu?.autoenablesItems = false
        route.setAccessibilityLabel(L10n.text("共享方式"))
        routePopup = route

        let target = displayChooser(placeholder: L10n.text("选择提词屏幕"), accessibilityLabel: L10n.text("提词屏幕"))
        if let selectedDisplayID, let index = displays.firstIndex(where: { $0.id == selectedDisplayID }) {
            target.selectItem(at: index + 1)
        }
        targetPopup = target
        let shared = displayChooser(placeholder: L10n.text("选择共享屏幕"), accessibilityLabel: L10n.text("共享屏幕"))
        sharedPopup = shared
        [route, target, shared].forEach {
            $0.target = self
            $0.action = #selector(routeChanged)
        }
        let sharedText = TeleprompterView.label(L10n.text("实际要共享的屏幕"), size: 14)
        sharedLabel = sharedText
        let guidance = TeleprompterView.label(
            L10n.text("选择具体共享方式。选择共享其他屏幕时，提词屏幕须与共享屏幕不同。"), size: 15
        )
        let start = TeleprompterView.button(L10n.text("显示测试卡"), target: self, action: #selector(beginTest))
        startButton = start
        let cancel = TeleprompterView.button(L10n.text("取消"), target: self, action: #selector(cancel))
        let column = TeleprompterView.column([
            guidance,
            route,
            TeleprompterView.row([TeleprompterView.label(L10n.text("放置提词的屏幕"), size: 14), target]),
            TeleprompterView.row([sharedText, shared]),
            TeleprompterView.row([cancel, start])
        ], spacing: 13)
        contentView = TeleprompterView.surface(column, margin: 18, appearance: .standard)
        guidance.widthAnchor.constraint(lessThanOrEqualToConstant: 464).isActive = true
        routeChanged()
        center()
        orderFrontRegardless()
    }

    @discardableResult
    func showReceiverCheck(pathLabel: String, testCardFrame: NSRect) -> Bool {
        guard let position = receiverPosition(avoiding: testCardFrame) else {
            conceal()
            return false
        }
        let path = TeleprompterView.label(L10n.text("已选路径 · \(pathLabel)"), size: 16, weight: .semibold)
        let guidance = TeleprompterView.label(
            L10n.text("在会议工具中启动已选共享，确认本机测试卡完整可见。请用独立接收端查看实时画面，并回看本次录制。切换共享前先隐藏，再重新核验。"), size: 14
        )
        let realtime = NSButton(checkboxWithTitle: L10n.text("实时画面未出现测试卡"), target: self, action: #selector(checksChanged))
        realtime.identifier = NSUserInterfaceItemIdentifier("TeleprompterReceiverCheckLive")
        let recording = NSButton(checkboxWithTitle: L10n.text("回看录制未出现测试卡"), target: self, action: #selector(checksChanged))
        recording.identifier = NSUserInterfaceItemIdentifier("TeleprompterReceiverCheckRecording")
        let submit = TeleprompterView.button(L10n.text("进入本地提词"), target: self, action: #selector(confirm))
        submit.isEnabled = false
        let cancel = TeleprompterView.button(L10n.text("返回保护中"), target: self, action: #selector(cancel))
        liveCheck = realtime
        recordingCheck = recording
        confirmButton = submit
        let column = TeleprompterView.column([
            path, guidance, realtime, recording, TeleprompterView.row([cancel, submit])
        ], spacing: 11)
        contentView = TeleprompterView.surface(column, margin: 16, appearance: .standard)
        guidance.widthAnchor.constraint(lessThanOrEqualToConstant: 408).isActive = true
        setFrame(position, display: false)
        guard !frame.intersects(testCardFrame) else {
            conceal()
            return false
        }
        orderFrontRegardless()
        return true
    }

    func conceal() {
        orderOut(nil)
        contentView = nil
    }

    override func close() { cancel() }

    private func displayChooser(placeholder: String, accessibilityLabel: String) -> NSPopUpButton {
        let chooser = NSPopUpButton(frame: .zero, pullsDown: false)
        chooser.addItems(withTitles: [placeholder] + displays.map(\.name))
        chooser.setAccessibilityLabel(accessibilityLabel)
        return chooser
    }

    private func display(at index: Int?) -> Display? {
        guard let index, index > 0, displays.indices.contains(index - 1) else { return nil }
        return displays[index - 1]
    }

    private var selection: (Route, UInt32, UInt32?)? {
        guard let target = display(at: targetPopup?.indexOfSelectedItem) else { return nil }
        switch routePopup?.indexOfSelectedItem {
        case 1: return (.windowOrTab, target.id, nil)
        case 2:
            guard let source = display(at: sharedPopup?.indexOfSelectedItem), source.id != target.id else { return nil }
            return (.otherDisplay, target.id, source.id)
        default: return nil
        }
    }

    private func receiverPosition(avoiding card: NSRect) -> NSRect? {
        let width: CGFloat = 442
        let height: CGFloat = 240
        let gap: CGFloat = 12
        for screen in NSScreen.screens {
            let area = TeleprompterPanel.visibleSafeArea(on: screen).insetBy(dx: gap, dy: gap)
            guard area.width >= width, area.height >= height else { continue }
            let x = min(max(card.midX - width / 2, area.minX), area.maxX - width)
            let y = min(max(card.midY - height / 2, area.minY), area.maxY - height)
            let candidates = [
                NSRect(x: x, y: min(card.minY - gap, area.maxY) - height, width: width, height: height),
                NSRect(x: min(card.minX - gap, area.maxX) - width, y: y, width: width, height: height),
                NSRect(x: max(card.maxX + gap, area.minX), y: y, width: width, height: height),
                NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
            ]
            if let available = candidates.first(where: { area.contains($0) && !$0.intersects(card) }) {
                return available
            }
        }
        return nil
    }

    @objc private func routeChanged() {
        let enabled = routePopup?.indexOfSelectedItem == 2
        sharedPopup?.isHidden = !enabled
        sharedLabel?.isHidden = !enabled
        startButton?.isEnabled = selection != nil
    }

    @objc private func beginTest() {
        guard let (route, target, shared) = selection else { return }
        onBegin(route, target, shared)
    }

    @objc private func checksChanged() {
        confirmButton?.isEnabled = liveCheck?.state == .on && recordingCheck?.state == .on
    }

    @objc private func confirm() {
        guard liveCheck?.state == .on, recordingCheck?.state == .on else { return }
        onConfirm(true, true)
    }

    @objc private func cancel() {
        conceal()
        onCancel()
    }
}

@MainActor
private enum TeleprompterView {
    enum Appearance { case dark, standard }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.lineBreakMode = .byWordWrapping
        return label
    }

    static func button(_ title: String, detail: String? = nil, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        if let detail {
            button.setAccessibilityLabel(detail)
            button.toolTip = detail
        }
        return button
    }

    static func column(_ children: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView(views: children)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.detachesHiddenViews = false
        return stack
    }

    static func row(_ children: [NSView]) -> NSStackView {
        let stack = NSStackView(views: children)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        return stack
    }

    static func surface(_ content: NSView, margin: CGFloat = 20, appearance: Appearance = .dark,
                        fills: Bool = false) -> NSView {
        let root = NSView()
        root.wantsLayer = true
        if appearance == .dark {
            root.appearance = NSAppearance(named: .darkAqua)
            root.layer?.backgroundColor = NSColor.black.cgColor
            root.layer?.borderColor = NSColor.white.withAlphaComponent(0.4).cgColor
            root.layer?.borderWidth = 1
        } else {
            root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        let trailing = fills ? content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin)
                             : content.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -margin)
        let bottom = fills ? content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margin)
                           : content.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -margin)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
            trailing,
            bottom
        ])
        return root
    }
}
