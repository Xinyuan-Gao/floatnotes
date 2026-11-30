import AppKit
import ApplicationServices

/// 一次「划词捕获」的结果
struct CapturedSelection {
    var text: String
    var sourceApp: String?
    var sourceTitle: String?
    var sourceURL: String?
    var method: String          // "AX" 或 "剪贴板"
    var capturedAt: Date = Date()
}

/// 从任意 App 捕获当前选中的文字与来源信息。
///
/// 主路径走 macOS 辅助功能 API（AXUIElement），能同时拿到选中文字、
/// 窗口标题，以及浏览器/阅读器暴露的文档 URL。
/// 拿不到文字时退回「模拟 ⌘C + 读剪贴板」，并会还原用户原来的剪贴板内容。
enum SelectionCapture {

    struct Source {
        fileprivate let application: NSRunningApplication
        fileprivate let element: AXUIElement
        fileprivate let focusedElement: AXUIElement?
        fileprivate let focusedWindow: AXUIElement?

        var appName: String? { application.localizedName }
        var isFrontmost: Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier
        }
    }

    enum Failure: Error {
        case permissionDenied
        case sourceUnavailable
        case noSelectedText
    }

    private static let attrFocusedElement = "AXFocusedUIElement" as CFString
    private static let attrFocusedWindow = "AXFocusedWindow" as CFString
    private static let attrSelectedText = "AXSelectedText" as CFString
    private static let attrDocument = "AXDocument" as CFString
    private static let attrURL = "AXURL" as CFString
    private static let attrTitle = "AXTitle" as CFString
    private static let attrParent = "AXParent" as CFString
    private static let attrRole = "AXRole" as CFString
    private static let attrChildren = "AXChildren" as CFString

    @MainActor private static var clipboardCaptureInProgress = false

    // MARK: - 权限

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 弹出系统授权引导（会跳到「系统设置 › 隐私与安全性 › 辅助功能」）
    @discardableResult
    static func requestPermission() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - 捕获

    /// 菜单展开前保留原 App 的焦点引用。用户触发捕获后再读选区。
    static func frontmostSource() -> Source? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        let trusted = isTrusted
        return Source(application: app, element: element,
                      focusedElement: trusted ? elementAttr(element, attrFocusedElement) : nil,
                      focusedWindow: trusted ? elementAttr(element, attrFocusedWindow) : nil)
    }

    @MainActor
    static func capture(from source: Source? = SelectionCapture.frontmostSource(),
                        allowClipboardFallback: Bool = true) async -> Result<CapturedSelection, Failure> {
        guard isTrusted else { return .failure(.permissionDenied) }
        guard let source, !source.application.isTerminated else { return .failure(.sourceUnavailable) }

        let focus = source.focusedElement ?? elementAttr(source.element, attrFocusedElement)
        let window = source.focusedWindow ?? elementAttr(source.element, attrFocusedWindow)
        let parents = focus.map(ancestors) ?? []
        let webArea = parents.first(where: isWebArea)
        if let text = [focus, webArea].compactMap({ $0 })
            .lazy.compactMap({ nonBlank(copyAttr($0, attrSelectedText) as? String) }).first {
            return .success(selection(text, in: source, window: window, webArea: webArea,
                                      ancestors: parents, method: "AX"))
        }

        // 只向仍在前台的原 App 发送 ⌘C，避免菜单把复制送错窗口。
        guard source.isFrontmost else { return .failure(.sourceUnavailable) }
        if allowClipboardFallback, let text = await clipboardSelection(from: source) {
            return .success(selection(text, in: source, window: window, webArea: webArea,
                                      ancestors: parents, method: "剪贴板"))
        }
        return .failure(source.isFrontmost ? .noSelectedText : .sourceUnavailable)
    }

    // MARK: - AX 来源

    private static func selection(_ text: String, in source: Source, window: AXUIElement?,
                                  webArea: AXUIElement?, ancestors: [AXUIElement],
                                  method: String) -> CapturedSelection {
        let area = webArea ?? window.flatMap(findWebArea)
        // 选区自身的 AXURL 可能只是文字所指向的超链接。页面来源应读原窗口或网页区域。
        let url = area.flatMap(documentURL) ?? window.flatMap(documentURL)
        let title = area.flatMap { nonBlank(copyAttr($0, attrTitle) as? String) }
            ?? window.flatMap { nonBlank(copyAttr($0, attrTitle) as? String) }
            ?? ancestors.lazy.compactMap { nonBlank(copyAttr($0, attrTitle) as? String) }.first
        return CapturedSelection(text: text, sourceApp: source.appName,
                                 sourceTitle: title, sourceURL: url, method: method)
    }

    private static func ancestors(of element: AXUIElement) -> [AXUIElement] {
        var elements = [element]
        while elements.count < 12, let last = elements.last,
              let parent = elementAttr(last, attrParent) {
            elements.append(parent)
        }
        return elements
    }

    private static func isWebArea(_ element: AXUIElement) -> Bool {
        copyAttr(element, attrRole) as? String == "AXWebArea"
    }

    /// 浏览器焦点可能落在工具栏。只在原窗口内寻找页面，并限制遍历范围。
    private static func findWebArea(_ window: AXUIElement) -> AXUIElement? {
        var elements = [window]
        let limit = 96
        var index = 0
        while index < elements.count {
            let element = elements[index]
            if isWebArea(element), documentURL(from: element) != nil { return element }
            index += 1
            guard elements.count < limit,
                  let children = copyAttr(element, attrChildren) as? [AXUIElement] else { continue }
            elements.append(contentsOf: children.prefix(limit - elements.count))
        }
        return nil
    }

    private static func documentURL(from element: AXUIElement) -> String? {
        for attr in [attrDocument, attrURL] {
            let value = copyAttr(element, attr)
            let raw = (value as? URL)?.absoluteString ?? (value as? String)
            guard let raw, let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  ["https", "http", "file"].contains(scheme) else { continue }
            return url.absoluteString
        }
        return nil
    }

    private static func elementAttr(_ element: AXUIElement, _ attr: CFString) -> AXUIElement? {
        guard let value = copyAttr(element, attr), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func copyAttr(_ element: AXUIElement, _ attr: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attr, &value)
        return err == .success ? value : nil
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    // MARK: - 剪贴板兜底

    @MainActor
    private static func clipboardSelection(from source: Source) async -> String? {
        guard !clipboardCaptureInProgress else { return nil }
        clipboardCaptureInProgress = true
        defer { clipboardCaptureInProgress = false }

        let pb = NSPasteboard.general
        let savedCount = pb.changeCount
        let savedTypes = (pb.pasteboardItems ?? []).map { Set($0.types) }
        let savedItems = PasteboardSnapshot.capture()
        // 跳过不能完整备份的内容，例如尚未提供数据的文件承诺。
        guard savedTypes == savedItems.map({ Set($0.keys) }),
              pb.changeCount == savedCount, source.isFrontmost,
              postCommandC(to: source.application.processIdentifier) else { return nil }

        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(1500)
        var emptyGeneration: Int?
        while clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            let count = pb.changeCount
            guard count != savedCount else { continue }
            guard source.isFrontmost else { return nil }
            // 浏览器可以先清空再异步写入。等到有实际项目才接受该次写入。
            if pb.pasteboardItems?.isEmpty != false {
                if emptyGeneration == nil { emptyGeneration = count }
                continue
            }
            let text = nonBlank(pb.string(forType: .string))
            try? await Task.sleep(for: .milliseconds(60))
            // 有更新的写入时放弃还原，避免覆盖用户刚复制的内容。
            guard pb.changeCount == count else { return nil }
            PasteboardSnapshot.restore(savedItems)
            return text
        }
        // 原 App 只清空但没写入时，恢复仍由这次复制占用的空版本。
        if let emptyGeneration, pb.changeCount == emptyGeneration,
           pb.pasteboardItems?.isEmpty != false, source.isFrontmost {
            PasteboardSnapshot.restore(savedItems)
        }
        return nil
    }

    private static func postCommandC(to pid: pid_t) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyC: CGKeyCode = 0x08   // 'c'
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyC, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyC, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}

// MARK: - 变成笔记内容

enum SelectionNote {

    /// 把捕获结果拼成 Markdown。纯函数，方便自检。
    static func markdown(for sel: CapturedSelection) -> String {
        var lines: [String] = []

        // 选中内容做成引用块
        let body = sel.text.trimmingCharacters(in: .whitespacesAndNewlines)
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            lines.append(t.isEmpty ? ">" : "> \(t)")
        }
        lines.append("")

        // 来源行
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let stamp = f.string(from: sel.capturedAt)

        var source: [String] = []
        if let title = sel.sourceTitle, !title.isEmpty {
            if let url = sel.sourceURL, !url.isEmpty {
                source.append("摘自 [\(title)](\(url))")
            } else {
                source.append("摘自《\(title)》")
            }
        } else if let url = sel.sourceURL, !url.isEmpty {
            source.append("摘自 \(url)")
        }
        if let app = sel.sourceApp, !app.isEmpty {
            source.append("via \(app)")
        }
        source.append(stamp)

        lines.append(source.joined(separator: " · "))
        lines.append("")

        return lines.joined(separator: "\n")
    }

    /// 笔记标题：取来源标题或选中内容首行
    static func noteTitle(for sel: CapturedSelection) -> String {
        let raw: String
        if let t = sel.sourceTitle, !t.isEmpty {
            raw = String(t.prefix(24))
        } else {
            let first = sel.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").first.map(String.init) ?? "摘录"
            raw = String(first.prefix(16))
        }
        return "摘录-" + sanitize(raw)
    }

    /// 文件名合法化：去掉路径分隔符与控制字符，压缩空白
    static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = s.unicodeScalars
            .map { bad.contains($0) ? " " : Character($0) }
            .reduce(into: "") { $0.append($1) }
        let collapsed = cleaned.split(separator: " ").joined(separator: " ")
        let trimmed = collapsed.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "未命名" : String(trimmed.prefix(40))
    }
}
