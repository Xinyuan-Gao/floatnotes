import AppKit

/// 钉图中的原位文字编辑器。文本与样式分别更新，让输入法保留候选词和选区。
final class PinnedTextEditor: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onTextChange: (() -> Void)?

    private let storage: NSTextStorage
    private var typography: (options: PinnedAnnotation.Options, imageRect: CGRect)?
    private var styleAttributes: [NSAttributedString.Key: Any] = [:]

    init(text: String) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: CGSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        self.storage = storage
        super.init(frame: .zero, textContainer: container)

        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        drawsBackground = false
        textContainerInset = .zero
        wantsLayer = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        string = text
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    func apply(options: PinnedAnnotation.Options, imageRect: CGRect) {
        if let typography, typography.options == options, typography.imageRect == imageRect { return }
        typography = (options, imageRect)
        styleAttributes = options.textAttributes(in: imageRect)
        textContainerInset = options.textInsets(in: imageRect)
        defaultParagraphStyle = styleAttributes[.paragraphStyle] as? NSParagraphStyle
        insertionPointColor = styleAttributes[.foregroundColor] as? NSColor ?? .textColor
        layer?.backgroundColor = options.textBackgroundColor?.cgColor
        layer?.cornerRadius = options.textCornerRadius(in: imageRect)
        updateTextStyle()
    }

    func desiredSize(maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard maxWidth > 0, maxHeight > 0, let typography else { return .zero }
        let (options, imageRect) = typography
        let inset = options.textInsets(in: imageRect)
        let font = options.textFont(in: imageRect)
        // 最后一行为空时仍给插入点留一行空间。
        let sample = string.isEmpty || string.last?.isNewline == true ? string + " " : string
        let contentWidth = max(1, maxWidth - inset.width * 2)
        let measured = options.textContentSize(sample, in: imageRect, maximumWidth: contentWidth)
        let minWidth = string.isEmpty ? font.pointSize * 1.6 : 0
        let lineHeight = layoutManager?.defaultLineHeight(for: font) ?? font.pointSize
        let width = ceil(max(minWidth, measured.width + 1) + inset.width * 2)
        let height = ceil(max(lineHeight, measured.height) + inset.height * 2)
        return CGSize(width: min(width, maxWidth), height: min(height, maxHeight))
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if event.keyCode == 53, let onCancel {
                onCancel()
                return
            }
            if isSubmit(event), let onCommit {
                onCommit()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !hasMarkedText(), isSubmit(event), let onCommit {
            onCommit()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func didChangeText() {
        updateTextStyle()
        super.didChangeText()
        onTextChange?()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updateTextStyle()
        onTextChange?()
    }

    private func isSubmit(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        return event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command
    }

    private func updateTextStyle() {
        guard !styleAttributes.isEmpty else { return }
        let range = NSRange(location: 0, length: storage.length)
        if range.length > 0 {
            // 只覆盖标注样式，保留输入法维护的下划线和组合子句属性。
            storage.beginEditing()
            for key in [NSAttributedString.Key.strokeWidth, .strokeColor] where styleAttributes[key] == nil {
                storage.removeAttribute(key, range: range)
            }
            storage.addAttributes(styleAttributes, range: range)
            storage.endEditing()
        }
        typingAttributes = styleAttributes
    }
}
