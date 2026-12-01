import AppKit
import WebKit

@MainActor
private final class NativeMenuCheck: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    private struct LanguageExpectations {
        let edit: Set<String>
        let alert: String
        let open: String
        let save: String
    }

    private static let expectations: [String: LanguageExpectations] = [
        "zh-Hans": .init(edit: ["剪切", "拷贝", "粘贴", "拼写和语法"], alert: "好", open: "打开", save: "保存"),
        "zh-Hant": .init(edit: ["剪下", "拷貝", "貼上", "拼字和文法檢查"], alert: "好", open: "打開", save: "儲存"),
        "en": .init(edit: ["Cut", "Copy", "Paste", "Spelling and Grammar"], alert: "OK", open: "Open", save: "Save"),
    ]

    private var window: NSWindow?
    private var expected: Set<String> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let identifier = Bundle.main.bundleIdentifier,
              identifier.hasPrefix("com.xy.floatnotes.wp075.menus."),
              CommandLine.arguments.count == 2,
              let expected = Self.expectations[CommandLine.arguments[1]] else {
            finish("isolated bundle and locale required")
        }
        let tag = CommandLine.arguments[1]
        self.expected = expected.edit

        let languages = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? []
        let bundleLanguages = Bundle.main.preferredLocalizations
        print("locale=\(tag) AppleLanguages=\(languages) bundlePreferred=\(bundleLanguages)")
        guard languages == [tag], bundleLanguages.first == tag,
              Bundle.main.developmentLocalization == "zh-Hans" else {
            finish("unexpected application or bundle language")
        }

        NSApp.setActivationPolicy(.accessory)
        checkDialogs(expected)
        let window = NSWindow(contentRect: NSRect(x: 230, y: 320, width: 260, height: 144),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.03
        window.hasShadow = false
        self.window = window
        let web = WKWebView(frame: NSRect(origin: .zero, size: window.frame.size))
        web.navigationDelegate = self
        window.contentView = web
        window.orderFrontRegardless()

        let text = NSTextView(frame: web.bounds)
        text.string = "Isolated menu fixture"
        text.setSelectedRange(NSRange(location: 0, length: 8))
        guard let event = rightMouseDown(), let textMenu = text.menu(for: event),
              check(textMenu, surface: "NSTextView") else {
            finish("native text menu did not match the application language")
        }

        NotificationCenter.default.addObserver(self, selector: #selector(menuWillTrack(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        web.loadHTMLString("""
        <!doctype html><html><body style="margin:12px 0 0;">
        <div id="editor" style="font-size:20px;padding-left:12px;"
        contenteditable="true">Isolated menu fixture</div></body></html>
        """, baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.finish("WKWebView never opened its native context menu")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("""
          const node = document.getElementById('editor');
          node.focus();
          getSelection().selectAllChildren(node);
          String(getSelection());
        """) { [weak self] result, error in
            guard let self, let window = self.window, let event = self.rightMouseDown() else { return }
            guard error == nil, result as? String == "Isolated menu fixture" else {
                self.finish("could not select the fixture inside WKWebView")
            }
            // Deliver only inside this test application, without moving the system cursor
            // or dispatching an event to the foreground app.
            window.sendEvent(event)
        }
    }

    @objc private func menuWillTrack(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        let matches = check(menu, surface: "WKWebView")
        menu.cancelTrackingWithoutAnimation()
        finish(matches ? nil : "native web menu did not match the application language")
    }

    private func rightMouseDown() -> NSEvent? {
        guard let window, let content = window.contentView else { return nil }
        return NSEvent.mouseEvent(with: .rightMouseDown,
                                  location: NSPoint(x: 50, y: content.bounds.height - 22), modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    }

    private func check(_ menu: NSMenu, surface: String) -> Bool {
        let titles = menu.items.map(\.title).filter { !$0.isEmpty }
        print("\(surface) titles=\(titles)")
        let missing = expected.subtracting(titles)
        if !missing.isEmpty { print("missing=\(missing.sorted())") }
        return missing.isEmpty
    }

    private func checkDialogs(_ expected: LanguageExpectations) {
        let alert = NSAlert()
        _ = alert.window
        let alertTitles = alert.buttons.map(\.title)
        let open = NSOpenPanel()
        let save = NSSavePanel()
        print("NSAlert buttons=\(alertTitles) NSOpenPanel prompt=\(open.prompt ?? "-")"
            + " NSSavePanel prompt=\(save.prompt ?? "-")")
        guard alertTitles == [expected.alert], open.prompt == expected.open, save.prompt == expected.save else {
            finish("default dialog labels did not match the application language")
        }
    }

    private func finish(_ failure: String?) -> Never {
        window?.orderOut(nil)
        if let failure { print("FAIL \(failure)") }
        let status: Int32 = failure == nil ? 0 : 1
        print("exit_code=\(status)")
        exit(status)
    }
}

let app = NSApplication.shared
private let check = NativeMenuCheck()
app.delegate = check
app.run()
