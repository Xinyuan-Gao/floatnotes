import AppKit
import WebKit

/// 承载块编辑器的 WKWebView 包装。
/// Swift ←→ JS 只走一条极简协议，方便以后把 BlockNote 换成 Lexical 或原生 NSTextView。
///
/// JS → Swift :
///   { type: "ready" }
///   { type: "change", markdown }
///   { type: "blankDragSnapshot", epoch, width, height, scale, rects } / { type: "blankDragInvalidated", epoch }
///   { type: "textStyleChange", slot, style } / { type: "textStyleChange", slot, reset: true }
///   { type: "textStyleChange", promote: true }
///   { type: "upload", id, name, mime, data }   粘贴图片，data 为 base64
///   { type: "log", text }
///
/// Swift → JS :
///   window.FloatNotes.load(markdown) / .setEditable(b) / .setFontSize(px)
///   window.FloatNotes.focus() / .exportNow() / ._uploadResult(id, filename)
///   window.FloatNotes.setTextStyles({ styles, fonts })
final class WebEditorView: NSView {

    enum TextStyleChange {
        case update(TextStyleSlot, TextStyleOverride)
        case reset(TextStyleSlot)
        case promote
    }

    struct AISelection {
        let token: String
        let preset: String
        let text: String
        let anchor: NSRect?
    }

    enum AIPlacement: String {
        case replace, below, start, end
    }

    enum AIEditResult: String {
        case ok, stale, empty, disabled, error
    }

    private(set) var webView: WKWebView!
    private var schemeHandler: EditorSchemeHandler?
    private var editorDir: URL?

    var onReady: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onTextStyleChange: ((TextStyleChange) -> Void)?
    var onFormatBarRequest: ((Bool) -> Void)?
    var onAISelectionRequest: ((AISelection) -> Void)?

    private var isReady = false
    var hasLoadedDocumentForPresentation: Bool { isReady }
    private var formatBarVisible = false
    private var formatMenuOpen = false
    private var pendingLoad: String?
    private var closeSnapshot: (id: String, suspendChangeBridge: Bool, completions: [(Bool, String?) -> Void])?
    private var acceptsChanges = true
    private var aiEnabled = false
    private var aiEditorReplies: [String: ([String: Any]?) -> Void] = [:]
    private var desiredNoteAppearance: ResolvedNoteAppearance?
    private var appliedNoteAppearance: ResolvedNoteAppearance?
    private struct BlankDragSnapshot {
        let size: NSSize
        let scale: CGFloat
        let rects: [NSRect]
    }
    private var blankDragEpoch = 0
    private var blankDragSnapshot: BlankDragSnapshot?
    private var blankDragSuspendedForResize = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        let cfg = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        let language = Self.jsString(L10n.languageTag)
        ucc.addUserScript(WKUserScript(source: "window.__floatNotesLanguage = \(language);",
                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.add(self, name: "floatnotes")
        cfg.userContentController = ucc
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true

        // ★ 自定义 scheme 必须在创建 WKWebView 之前注册
        if let dir = Self.locateEditorDir() {
            editorDir = dir
            // 背景图放在 bundle 的 Resources 下
            let res = Bundle.main.resourceURL
            let handler = EditorSchemeHandler(
                editorDir: dir,
                backgroundsDir: res?.appendingPathComponent("backgrounds"),
                thumbsDir: res?.appendingPathComponent("background-thumbs")
            )
            cfg.setURLSchemeHandler(handler, forURLScheme: EditorSchemeHandler.scheme)
            schemeHandler = handler
        }

        webView = WKWebView(frame: bounds, configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.navigationDelegate = self
        webView.underPageBackgroundColor = .clear
        // WebKit's public under-page color covers scroll areas. Suppress the separate built-in
        // page fill when available so the editor can composite its paper without fading text.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        addSubview(webView)

        loadEditor()
    }

    // MARK: - 资源定位

    /// 依次尝试：环境变量 → .app bundle → 源码目录（方便 swift run 调试）
    private static func locateEditorDir() -> URL? {
        func hasIndex(_ dir: URL) -> Bool {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("index.html").path)
        }

        if let env = ProcessInfo.processInfo.environment["FLOATNOTES_EDITOR_DIR"] {
            let u = URL(fileURLWithPath: env)
            if hasIndex(u) { return u }
        }
        if let idx = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "editor") {
            return idx.deletingLastPathComponent()
        }
        let sourceRelative = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // Sources/FloatNotes
            .deletingLastPathComponent()      // Sources
            .deletingLastPathComponent()      // spike
            .appendingPathComponent("editor-src/dist")
        if hasIndex(sourceRelative) { return sourceRelative }

        let cwdRelative = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("editor-src/dist")
        return hasIndex(cwdRelative) ? cwdRelative : nil
    }

    private func loadEditor() {
        guard editorDir != nil else {
            onLog?("[editor] ✗ 找不到编辑器资源（index.html）")
            return
        }
        guard let url = URL(string: "\(EditorSchemeHandler.scheme)://editor/index.html") else { return }
        onLog?("[editor] 加载 \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    // MARK: - 空白拖动命中缓存

    /// Receives a point in WKWebView coordinates, as returned by `webView.convert(_:from:)`.
    /// Mouse tracking only reads this cache. A missing or stale snapshot leaves the click to WebKit.
    func canBeginBlankDrag(at point: NSPoint) -> Bool {
        guard isReady, acceptsChanges, closeSnapshot == nil, !formatMenuOpen, !blankDragSuspendedForResize,
              let webView, webView.bounds.contains(point),
              let snapshot = blankDragSnapshot, matchesBlankDragViewport(snapshot) else { return false }
        let bounds = webView.bounds
        let x = point.x - bounds.minX
        let y = webView.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y
        return snapshot.rects.contains { $0.contains(NSPoint(x: x, y: y)) }
    }

    private func matchesBlankDragViewport(_ snapshot: BlankDragSnapshot) -> Bool {
        guard let webView, let window, webView.pageZoom == 1 else { return false }
        let size = webView.bounds.size
        return abs(snapshot.size.width - size.width) < 1 && abs(snapshot.size.height - size.height) < 1
            && abs(snapshot.scale - window.backingScaleFactor) < 0.001
    }

    override func setFrameSize(_ newSize: NSSize) {
        if !blankDragSuspendedForResize && frame.size != newSize { blankDragSnapshot = nil }
        super.setFrameSize(newSize)
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        guard !blankDragSuspendedForResize else { return }
        blankDragSuspendedForResize = true
        syncBlankDragResizeState()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        guard blankDragSuspendedForResize else { return }
        blankDragSuspendedForResize = false
        syncBlankDragResizeState()
    }

    private func syncBlankDragResizeState() {
        blankDragSnapshot = nil
        guard isReady else { return }
        blankDragEpoch += 1
        let size = webView.bounds.size
        evaluate("window.FloatNotes?.setBlankDragSuspended?.(\(blankDragSuspendedForResize), \(blankDragEpoch), \(size.width), \(size.height));")
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let snapshot = blankDragSnapshot, !matchesBlankDragViewport(snapshot) {
            blankDragSnapshot = nil
        }
    }

    private func receiveBlankDragSnapshot(_ body: [String: Any]) {
        guard let width = body["width"] as? Double, let height = body["height"] as? Double,
              let scale = body["scale"] as? Double, [width, height, scale].allSatisfy({ $0.isFinite && $0 > 0 }),
              let values = body["rects"] as? [[String: Double]], values.count <= 48 else { return }
        let rects = values.compactMap { fields -> NSRect? in
            guard let x = fields["x"], let y = fields["y"], let w = fields["width"], let h = fields["height"],
                  [x, y, w, h].allSatisfy(\.isFinite), x >= 0, y >= 0,
                  w > 0, h > 0, x + w <= width, y + h <= height else { return nil }
            return NSRect(x: x, y: y, width: w, height: h)
        }
        guard rects.count == values.count else { return }
        let snapshot = BlankDragSnapshot(size: NSSize(width: width, height: height), scale: scale, rects: rects)
        guard matchesBlankDragViewport(snapshot) else { return }
        blankDragSnapshot = snapshot
    }

    // MARK: - Swift → JS

    func renderNoteAppearance(_ resolved: ResolvedNoteAppearance) {
        desiredNoteAppearance = resolved
        syncNoteAppearance()
    }

    private func syncNoteAppearance() {
        guard isReady, let desiredNoteAppearance, desiredNoteAppearance != appliedNoteAppearance,
              let data = try? JSONEncoder().encode(desiredNoteAppearance),
              let json = String(data: data, encoding: .utf8) else { return }
        appliedNoteAppearance = desiredNoteAppearance
        evaluate("void window.FloatNotes?.setNoteAppearance?.(\(json));", changesLayout: true)
    }

    func load(markdown: String) {
        guard isReady else { pendingLoad = markdown; return }
        evaluate("window.FloatNotes && void window.FloatNotes.load(\(Self.jsString(markdown)));", changesLayout: true)
    }

    func setEditable(_ editable: Bool) {
        evaluate("void (window.FloatNotes && window.FloatNotes.setEditable(\(editable)));", changesLayout: true)
    }

    /// 先暂停编辑，再从 WebKit 取最终快照，包含尚未送达的自动保存内容。
    func snapshotForClose(suspendChangeBridge: Bool = true, completion: @escaping (Bool, String?) -> Void) {
        guard isReady else { completion(true, nil); return }
        if closeSnapshot != nil {
            if suspendChangeBridge { closeSnapshot?.suspendChangeBridge = true }
            closeSnapshot?.completions.append(completion)
            return
        }

        let id = UUID().uuidString
        closeSnapshot = (id, suspendChangeBridge, [completion])
        blankDragSnapshot = nil
        // 本机 SDK 的 callAsyncJavaScript 无法回传结果，复用现有的消息通道。
        webView.evaluateJavaScript("""
        void (async () => {
          const id = \(Self.jsString(id));
          const send = (result) =>
            window.webkit.messageHandlers.floatnotes.postMessage({ type: "closeSnapshot", id, ...result });
          try {
            window.FloatNotes.setEditable(false);
            const markdown = await window.FloatNotes.flushForClose();
            send({ markdown });
          } catch (error) {
            send({ error: String(error) });
          }
        })();
        """) { [weak self] _, error in
            if let error {
                self?.finishCloseSnapshot(id, markdown: nil, error: error.localizedDescription)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.finishCloseSnapshot(id, markdown: nil, error: "等待编辑器超时")
        }
    }

    private func finishCloseSnapshot(_ id: String, markdown: String?, error: String?) {
        guard let snapshot = closeSnapshot, snapshot.id == id else { return }
        closeSnapshot = nil
        if let error { onLog?("[editor] 关窗保存失败: \(error)") }
        if error == nil, snapshot.suspendChangeBridge { acceptsChanges = false }
        for completion in snapshot.completions { completion(error == nil, markdown) }
    }

    func resumeEditing() {
        acceptsChanges = true
        setEditable(true)
    }

    /// 已关窗的 WebKit 回调可能仍在队列里，先断开读写桥再释放窗口。
    func detachFromNote() {
        acceptsChanges = false
        blankDragSnapshot = nil
        onReady = nil
        onChange = nil
        onTextStyleChange = nil
        onFormatBarRequest = nil
        onAISelectionRequest = nil
        let replies = aiEditorReplies.values
        aiEditorReplies.removeAll()
        for reply in replies { reply(nil) }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "floatnotes")
        webView.stopLoading()
    }

    func setFormatBarVisible(_ visible: Bool) {
        formatBarVisible = visible
        guard isReady else { return }
        evaluate("void window.FloatNotes.setFormatBarVisible(\(visible));", changesLayout: true)
    }

    func setAIEnabled(_ enabled: Bool) {
        guard aiEnabled != enabled else { return }
        aiEnabled = enabled
        if isReady { syncAIEnabled() }
    }

    private func syncAIEnabled() {
        evaluate("void window.FloatNotes.setAIEnabled(\(aiEnabled));", changesLayout: true)
    }

    /// 通过已就绪的编辑器序列化当前文档，包含尚未防抖落盘的内容。
    func readForAI(completion: @escaping (String?) -> Void) {
        callAIEditor("window.FloatNotes.readForAI()") { result in
            completion(result?["markdown"] as? String)
        }
    }

    struct AIEditPlan {
        let before: String
        let after: String
        let blockID: String
        let hasUnpostedChanges: Bool
    }

    func recordMultimodalSelection(completion: @escaping (String?) -> Void) {
        guard aiEnabled, isReady, acceptsChanges, closeSnapshot == nil else { completion(nil); return }
        evaluate("window.FloatNotes?.recordMultimodalSelection()") { result in
            completion((result as? [String: Any])?["token"] as? String)
        }
    }

    func prepareAIResult(_ markdown: String, placement: AIPlacement, selection: String?, operationID: UUID,
                         requireLiveSelection: Bool = false, completion: @escaping (AIEditResult, AIEditPlan?) -> Void) {
        let token = selection.map(Self.jsString) ?? "null"
        let id = Self.jsString(operationID.uuidString)
        let expiresAt = Int(Date().addingTimeInterval(Self.aiReplyTimeout).timeIntervalSince1970 * 1_000)
        let expression = "window.FloatNotes.planAIResult(\(Self.jsString(markdown)), "
            + "\(Self.jsString(placement.rawValue)), \(token), \(id), \(expiresAt), \(requireLiveSelection))"
        callAIEditor(expression) { [weak self] result in
            let status = (result?["status"] as? String).flatMap(AIEditResult.init(rawValue:)) ?? .error
            guard status == .ok, let before = result?["before"] as? String,
                  let after = result?["after"] as? String, let block = result?["blockID"] as? String else {
                self?.finishAIResult(operationID, commit: false)
                completion(status, nil)
                return
            }
            self?.acceptsChanges = false
            completion(.ok, AIEditPlan(before: before, after: after, blockID: block,
                                       hasUnpostedChanges: result?["unposted"] as? Bool == true))
        }
    }

    func finishAIResult(_ operationID: UUID, commit: Bool, completion: ((Bool) -> Void)? = nil) {
        evaluate("window.FloatNotes?.finishAIResult(\(Self.jsString(operationID.uuidString)), \(commit)) ?? false", changesLayout: true) {
            [weak self] result in
            self?.acceptsChanges = true
            completion?(result as? Bool == true)
        }
    }

    private static let aiReplyTimeout: TimeInterval = 5

    /// WebKit evaluateJavaScript 无法直接回传异步结果，沿用编辑器原生消息通道。
    private func callAIEditor(_ expression: String, completion: @escaping ([String: Any]?) -> Void) {
        guard aiEnabled, isReady, acceptsChanges, closeSnapshot == nil else { completion(nil); return }
        let id = UUID().uuidString
        aiEditorReplies[id] = completion
        evaluate("""
        void (async () => {
          let result;
          try { result = await (\(expression)); }
          catch { result = { status: "error" }; }
          window.webkit.messageHandlers.floatnotes.postMessage({
            type: "aiEditorReply", id: \(Self.jsString(id)), result
          });
        })();
        """)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.aiReplyTimeout) { [weak self] in
            self?.aiEditorReplies.removeValue(forKey: id)?(nil)
        }
    }

    private func aiAnchor(_ body: [String: Any]) -> NSRect? {
        guard let values = body["rect"] as? [String: Double], let window,
              let x = values["x"], let y = values["y"], let width = values["width"],
              let height = values["height"], [x, y, width, height].allSatisfy(\.isFinite),
              width > 0, height > 0 else { return nil }
        let rect = NSRect(x: x, y: webView.isFlipped ? y : webView.bounds.height - y - height,
                          width: width, height: height)
        return window.convertToScreen(webView.convert(rect, to: nil))
    }

    @discardableResult
    func dismissFormatMenuIfOpen() -> Bool {
        guard formatMenuOpen else { return false }
        formatMenuOpen = false
        evaluate("void window.FloatNotes.dismissFormatMenu();", changesLayout: true)
        return true
    }

    private static let fontOptions = FontCatalog.all.map { ["id": $0.key, "label": $0.label, "css": $0.css] }

    func setTextStyles(_ styles: [String: ResolvedTextStyle]) {
        struct Payload: Encodable {
            let styles: [String: ResolvedTextStyle]
            let fonts: [[String: String]]
        }
        guard isReady,
              let data = try? JSONEncoder().encode(Payload(styles: styles, fonts: Self.fontOptions)),
              let json = String(data: data, encoding: .utf8) else { return }
        evaluate("void window.FloatNotes.setTextStyles(\(json));", changesLayout: true)
    }

    func setFontSize(_ size: Double) {
        evaluate("void (window.FloatNotes && window.FloatNotes.setFontSize(\(size)));", changesLayout: true)
    }

    /// 往文档末尾追加一段 Markdown（今日笔记用）
    func appendMarkdown(_ markdown: String, completion: @escaping (Bool) -> Void) {
        evaluate("window.FloatNotes._startAppend(\(Self.jsString(markdown)));", changesLayout: true) { _ in
            self.pollAppend(attempt: 0, completion: completion)
        }
    }

    private func pollAppend(attempt: Int, completion: @escaping (Bool) -> Void) {
        if attempt > 25 { completion(false); return }
        evaluate("window.__fnAppend ? JSON.stringify(window.__fnAppend) : 'null'") { [weak self] raw in
            guard let self else { return }
            guard let s = raw as? String, s != "null",
                  let d = s.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  (o["done"] as? Bool) == true else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    self.pollAppend(attempt: attempt + 1, completion: completion)
                }
                return
            }
            completion(o["ok"] as? Bool ?? false)
        }
    }

    /// 已应用的背景。applySettings() 在任何设置变动时都会对每个窗口调一遍，
    /// 不缓存的话背景会被反复重设、日志刷屏（真发生过）。
    private var appliedBackground: String?

    /// 背景图。传 "none" 表示不要背景。
    func setBackground(_ key: String, isDark: Bool) {
        guard appliedBackground != key else { return }
        appliedBackground = key
        evaluate("void (window.FloatNotes && window.FloatNotes.setBackground("
               + "\(Self.jsString(key)), \(isDark)));", changesLayout: true)
    }

    /// 正文字体（CSS font-family）
    func setFontFamily(_ css: String) {
        evaluate("void (window.FloatNotes && window.FloatNotes.setFontFamily(\(Self.jsString(css))));", changesLayout: true)
    }

    /// mode: "auto" | "light" | "dark"
    func setTheme(_ mode: String) {
        evaluate("void (window.FloatNotes && window.FloatNotes.setTheme(\(Self.jsString(mode))));", changesLayout: true)
    }

    func focusEditor() {
        evaluate("window.FloatNotes && window.FloatNotes.focus();", changesLayout: true)
        window?.makeFirstResponder(webView)
    }

    func requestExport() {
        evaluate("window.FloatNotes && void window.FloatNotes.exportNow();")
    }

    /// 让 WKWebView 自己把页面渲染成图片。
    /// 这条路不需要「屏幕录制」权限，因为内容是 WebKit 自己画的，不是截屏。
    func snapshot(completion: @escaping (NSImage?) -> Void) {
        let cfg = WKSnapshotConfiguration()
        cfg.rect = webView.bounds
        webView.takeSnapshot(with: cfg) { image, error in
            if let error { self.onLog?("[snapshot] 失败: \(error.localizedDescription)") }
            completion(image)
        }
    }

    /// 在编辑器里执行任意 JS 并把结果回传（自检 / 调试用）
    func evaluate(_ js: String, changesLayout: Bool = false, completion: ((Any?) -> Void)? = nil) {
        let script: String
        if changesLayout && isReady {
            blankDragSnapshot = nil
            blankDragEpoch += 1
            script = "window.FloatNotes?.invalidateBlankDrag?.(\(blankDragEpoch));\n" + js
        } else {
            script = js
        }
        webView.evaluateJavaScript(script) { [weak self] result, error in
            if let error {
                self?.onLog?("[editor] JS 执行出错: \(error.localizedDescription)")
            }
            completion?(result)
        }
    }

    /// 执行一段可以返回 Promise 的 JS，等待 WebKit 回传求值结果。
    func evaluateAsync(_ body: String,
                       arguments: [String: Any] = [:],
                       completion: @escaping (Any?) -> Void) {
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { [weak self] result in
            switch result {
            case .success(let value):
                completion(value)
            case .failure(let error):
                self?.onLog?("[editor] JS 异步执行出错: \(error.localizedDescription)")
                completion(nil)
            }
        }
    }

    static func jsString(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s], options: [])
        let arr = String(data: data, encoding: .utf8)!
        return String(arr.dropFirst().dropLast())   // 去掉外层 [ ]
    }
}

extension WebEditorView: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        blankDragSnapshot = nil
        blankDragEpoch += 1
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        blankDragSnapshot = nil
        blankDragEpoch += 1
    }
}

extension WebEditorView: WKScriptMessageHandler {

    func userContentController(_ ucc: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            isReady = true
            appliedNoteAppearance = nil
            syncNoteAppearance()
            if blankDragSuspendedForResize { syncBlankDragResizeState() }
            onLog?("[editor] ✓ 编辑器就绪")
            setFormatBarVisible(formatBarVisible)
            if aiEnabled { syncAIEnabled() }
            onReady?()
            if let pending = pendingLoad {
                pendingLoad = nil
                load(markdown: pending)
            }

        case "change":
            if acceptsChanges { onChange?(body["markdown"] as? String ?? "") }

        case "blankDragSnapshot", "blankDragInvalidated":
            guard isReady, acceptsChanges, !blankDragSuspendedForResize, message.frameInfo.isMainFrame,
                  message.frameInfo.request.url?.scheme == EditorSchemeHandler.scheme,
                  body["epoch"] as? Int == blankDragEpoch else { return }
            blankDragSnapshot = nil
            if type == "blankDragSnapshot" {
                receiveBlankDragSnapshot(body)
            }

        case "textStyleChange":
            // 和正文变更一样，关窗快照返回前仍接收已在 WebKit 发出的消息。
            guard acceptsChanges else { return }
            if body["promote"] as? Bool == true {
                onTextStyleChange?(.promote)
            } else if let rawSlot = body["slot"] as? String, let slot = TextStyleSlot(rawValue: rawSlot) {
                if body["reset"] as? Bool == true {
                    onTextStyleChange?(.reset(slot))
                } else if let properties = body["style"] as? [String: Any],
                          let data = try? JSONSerialization.data(withJSONObject: properties),
                          let style = try? JSONDecoder().decode(TextStyleOverride.self, from: data) {
                    onTextStyleChange?(.update(slot, style))
                }
            }

        case "setFormatBar":
            if acceptsChanges, closeSnapshot == nil, let open = body["open"] as? Bool {
                onFormatBarRequest?(open)
            }

        case "formatMenuState":
            formatMenuOpen = body["open"] as? Bool == true

        case "askSelectionAI":
            guard aiEnabled, acceptsChanges, closeSnapshot == nil,
                  let token = body["token"] as? String, let preset = body["preset"] as? String,
                  let text = body["text"] as? String, !text.isEmpty else { return }
            onAISelectionRequest?(AISelection(token: token, preset: preset, text: text, anchor: aiAnchor(body)))

        case "aiEditorReply":
            if let id = body["id"] as? String {
                aiEditorReplies.removeValue(forKey: id)?(body["result"] as? [String: Any])
            }

        case "closeSnapshot":
            if let id = body["id"] as? String {
                finishCloseSnapshot(id, markdown: body["markdown"] as? String,
                                    error: body["error"] as? String)
            }

        case "upload":
            if acceptsChanges { handleUpload(body) }

        case "log":
            onLog?("[editor] \(body["text"] as? String ?? "")")

        default:
            break
        }
    }

    /// 图片粘贴：JS 把文件读成 base64 传过来，这里落盘到附件目录，
    /// 再把文件名回传给编辑器（编辑器拼成 floatnotes://media/<名> 显示）。
    private func handleUpload(_ body: [String: Any]) {
        let id = body["id"] as? String ?? ""
        guard let b64 = body["data"] as? String,
              let data = Data(base64Encoded: b64) else {
            onLog?("[editor] 附件解码失败")
            replyUpload(id: id, filename: nil)
            return
        }
        let filename = NoteStore.shared.saveAttachment(
            data: data,
            preferredName: body["name"] as? String,
            mime: body["mime"] as? String
        )
        onLog?("[editor] 附件已保存 \(filename ?? "失败")（\(data.count) 字节）")
        replyUpload(id: id, filename: filename)
    }

    private func replyUpload(id: String, filename: String?) {
        let arg = filename.map { Self.jsString($0) } ?? "null"
        evaluate("window.FloatNotes && window.FloatNotes._uploadResult("
                 + "\(Self.jsString(id)), \(arg));")
    }
}
