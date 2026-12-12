// Compile only into a disposable review bundle. All images and notes are synthetic.
import AppKit
import WebKit
import CryptoKit

@MainActor enum TypographyNativeCheck {
    static var base: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["FLOATNOTES_TYPOGRAPHY_REVIEW"]!) }
    static var evidence: URL { base.appendingPathComponent("evidence") }
    static func require(_ value: Bool, _ message: String) {
        guard value else { print("FAIL \(message)"); exit(1) }; print("PASS \(message)")
    }
    static func pause(_ milliseconds: UInt64 = 150) async { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }
    static func js(_ editor: WebEditorView, _ script: String) async throws -> Any? {
        try await editor.webView.evaluateJavaScript(script)
    }
    static func png(_ image: NSImage, _ name: String) throws {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { exit(2) }
        try data.write(to: evidence.appendingPathComponent(name))
    }
    static func demo() {
        Settings.shared.changeTextStyle(for:"字体与选区验收",slot:.body,using:.init(size:14))
        NoteWindowManager.shared.open("字体与选区验收")
        let size = CGSize(width:640,height:380)
        let image = NSImage(size:size,flipped:false) { rect in
            NSColor(srgbRed:0.97,green:0.96,blue:0.91,alpha:1).setFill();rect.fill()
            NSAttributedString(string:"模拟截图画布 · 无屏幕采集",attributes:[.font:NSFont.systemFont(ofSize:20),.foregroundColor:NSColor.secondaryLabelColor]).draw(at:CGPoint(x:26,y:320))
            return true
        }
        let panel = PinnedImageManager.shared.pin(image)
        if let canvas = panel.contentView as? PinnedImageView {
            var options = PinnedAnnotation.Options(tool:.text,sourceSize:size);options.fontFamily="hannotate";options.weight=3
            canvas.addAnnotation(.init(tool:.text,options:options,points:[.init(x:0.06,y:0.35)],text:"统一性与野生感"))
            canvas.chooseTool(.text);canvas.setSelection(0);canvas.hovering=true;canvas.updateToolbarVisibility()
        }
    }
    static func run() async {
        do {
            require(Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.typographyreview.") == true, "isolated bundle")
            let source = CGSize(width: 850, height: 620)
            let target = CGRect(origin: .zero, size: source)
            let background = NSImage(size: source, flipped: false) { rect in
                NSColor(srgbRed: 0.97, green: 0.96, blue: 0.91, alpha: 1).setFill(); rect.fill(); return true
            }
            let cg = background.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            let canvas = PinnedImageView(image: background, frame: target, original: cg)
            let panel = PinnedImagePanel(image: background, frame: target)
            panel.contentView = canvas;panel.orderFront(nil)
            canvas.chooseTool(.text)
            let fonts = Array(FontCatalog.all.dropFirst(8))
            require(fonts.count == 9, "9 distinct locally installed additions")
            var names = Set<String>();var pixelHashes = Set<String>()
            var rows: [PinnedAnnotation] = []
            for (index, font) in fonts.enumerated() {
                let resolved = FontCatalog.nativeFont(for: font.key, size: 28)
                require(FontCatalog.supportsChinese(resolved) && names.insert(resolved.fontName).inserted,
                        "\(font.label): \(resolved.fontName), real Chinese coverage, distinct face")
                canvas.beginText(at: CGPoint(x: 0.04, y: 0.08), index: nil)
                canvas.textSession!.editor.string = "统一性与野生感 · \(font.label)"
                let menu = canvas.toolbar!.buildFontMenu()
                let item = menu.items.first { $0.title == font.label }!
                require(item.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) is NSFont, "native font menu preview")
                require(NSApp.sendAction(item.action!, to: item.target, from: item), "native font menu selection")
                require(canvas.textSession!.options.fontFamily == font.key, "new annotation font updates")
                let liveFont = canvas.textSession!.editor.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
                require(liveFont.fontName == resolved.fontName, "NSTextView matches selected face")
                canvas.finishText(commit: true)
                let annotation = canvas.annotations.last!
                require(annotation.options.textFont(in: target).fontName == resolved.fontName, "canvas/export font matches live editor")
                let export = PinnedAnnotation.composite(cg, annotations: [PinnedAnnotation(tool: .text, options: annotation.options, points: [.init(x:0.05,y:0.1)], text:"统一性与野生感")])!
                let data = NSBitmapImageRep(cgImage: export).representation(using: .png, properties: [:])!
                require(pixelHashes.insert(SHA256.hash(data:data).description).inserted, "export uses distinct glyph pixels")
                try data.write(to: evidence.appendingPathComponent("annotation-\(font.key).png"))
                var row = annotation;row.points = [.init(x:0.05,y:0.055 + Double(index)*0.105)];row.options.weight = 2
                rows.append(row)
                // Editing existing text, changing font, commit, then annotation undo.
                let last = canvas.annotations.count - 1
                canvas.beginText(at: annotation.points[0], index: last)
                var changed = canvas.textSession!.options;changed.fontFamily = "kaiti"
                canvas.applyOptions(changed);canvas.finishText(commit: true)
                require(canvas.annotations[last].options.fontFamily == "kaiti", "existing annotation font edit")
                canvas.undoAnnotation()
                require(canvas.annotations[last].options.fontFamily == font.key, "existing annotation font undo")
            }
            let sheet = PinnedAnnotation.composite(cg, annotations: rows)!
            try png(NSImage(cgImage:sheet,size:source), "annotation-font-sheet.png")
            require(FontCatalog.nativeFont(for:"missing-font",size:18).fontName == NSFont.systemFont(ofSize:18,weight:.medium).fontName,
                    "missing native font safely uses system")
            // Narrow canvas exposes the same font choices through overflow.
            canvas.frame.size = .init(width:100,height:80);canvas.toolbar!.layout(in:canvas.bounds)
            require(canvas.toolbar!.buildFontMenu().items.count == FontCatalog.all.count, "narrow canvas font menu retains all choices")
            panel.orderOut(nil)

            let window = NSWindow(contentRect: CGRect(x:0,y:0,width:620,height:680),styleMask:[.titled],backing:.buffered,defer:false)
            let editor = WebEditorView(frame:window.contentView!.bounds);window.contentView = editor;window.orderFront(nil)
            for _ in 0..<100 { if editor.hasLoadedDocumentForPresentation { break };await pause(100) }
            require(editor.hasLoadedDocumentForPresentation,"production WKWebView ready")
            Settings.shared.changeTextStyle(for:"TypographyFixture",slot:.body,using:.init(size:14))
            editor.setTextStyles(Settings.shared.textStyles(for:"TypographyFixture"))
            var lastMarkdown = "";editor.onChange = { lastMarkdown = $0 }
            var styleMessages = 0;editor.onTextStyleChange = { _ in styleMessages += 1 }
            editor.load(markdown:"前缀 统一性与野生感 后缀\n\n是")
            await pause(350)
            _ = try await js(editor,"FloatNotes.setFormatBarVisible(true);FloatNotes.setAIEnabled(true)")
            await pause()
            _ = try await js(editor,"""
            (()=>{let e=document.querySelector('.bn-editor');e.focus();let n=e.querySelector('.bn-inline-content').firstChild;
              let r=new Range();r.setStart(n,3);r.setEnd(n,10);getSelection().removeAllRanges();getSelection().addRange(r)})()
            """)
            await pause()
            _ = try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger').click()")
            await pause()
            require(try await js(editor,"document.querySelector('.fn-style-scope').textContent") as? String == "仅选中文字", "native Aa selection scope")
            for _ in 0..<2 {
                _ = try await js(editor,"document.querySelector('.fn-format-popover [aria-label=增大字号]').click()")
                await pause()
            }
            require(try await js(editor,"document.querySelector('.fn-format-popover output').textContent") as? String == "16pt", "native continuous 14→16")
            let values = try await js(editor,"""
            JSON.stringify([...document.querySelectorAll('.bn-inline-content')].slice(0,2).map(e=>{
            let w=document.createTreeWalker(e,NodeFilter.SHOW_TEXT),n,out=[];
            while(n=w.nextNode())for(let c of n.textContent)out.push(parseFloat(getComputedStyle(n.parentElement).fontSize));return out}))
            """) as! String
            require(values == "[[14,14,14,16,16,16,16,16,16,16,14,14,14],[14]]", "native original suffix/prefix and other paragraph remain 14")
            require(styleMessages == 0,"native selection does not update note/global defaults")
            // WebKit/CoreText rendering must choose real distinct faces, not fallback.
            var webHashes = Set<String>()
            for font in fonts {
                _ = try await js(editor,"document.querySelector('.fn-format-popover [data-font=\(font.key)]').click()")
                await pause(250)
                let family = try await js(editor,"getComputedStyle(document.querySelector('[data-style-type=fontFamily]')).fontFamily") as! String
                require(family.contains(font.previewFont!), "native WebKit font \(font.key)")
                require(try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger-label').textContent") as? String == font.label,
                        "native dock shows selected font \(font.key)")
                _ = try await js(editor,"FloatNotes.dismissFormatMenu()")
                await pause()
                let snapshot = await withCheckedContinuation { continuation in
                    let cfg = WKSnapshotConfiguration(); cfg.rect = CGRect(x: 0, y: 36, width: 240, height: 35)
                    editor.webView.takeSnapshot(with:cfg) { image, _ in continuation.resume(returning:image) }
                }
                let image = snapshot!
                try png(image,"web-font-\(font.key).png")
                let data = try Data(contentsOf:evidence.appendingPathComponent("web-font-\(font.key).png"))
                require(webHashes.insert(SHA256.hash(data:data).description).inserted,"native WebKit distinct rendered glyphs \(font.key)")
                _ = try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger').click()")
                await pause()

            }
            await withCheckedContinuation { continuation in editor.snapshot { image in
                if let image { try? png(image,"native-editor-selection.png") };continuation.resume()
            } }
            // Stable dock feedback: two independent font history entries, reopen, undo,
            // mixed range and the inherited prefix, all within the same synthetic note.
            for key in ["hannotate", "yuppy"] {
                _ = try await js(editor,"document.querySelector('.fn-format-popover [data-font=\(key)]').click()")
                await pause(650)
            }
            _ = try await js(editor,"FloatNotes.dismissFormatMenu()")
            await pause()
            _ = try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger').click()")
            await pause()
            require(try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger-label').textContent") as? String == "雅痞体", "native stable font label after reopen")
            require(try await js(editor,"document.querySelector('.fn-format-popover [data-font=yuppy]').getAttribute('aria-pressed')") as? String == "true", "native reopened panel matches font label")
            await withCheckedContinuation { continuation in editor.snapshot { image in
                if let image { try? png(image,"native-font-feedback-after.png") };continuation.resume()
            } }
            _ = try await js(editor,"FloatNotes.dismissFormatMenu();document.querySelector('.bn-editor').dispatchEvent(new KeyboardEvent('keydown',{key:'z',code:'KeyZ',keyCode:90,metaKey:true,bubbles:true,cancelable:true}))")
            await pause()
            require(try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger-label').textContent") as? String == "手札体", "native undo updates font label")
            _ = try await js(editor,"""
            (()=>{let e=document.querySelector('.bn-editor');e.focus();let n=e.querySelector('.bn-inline-content').firstChild;
              getSelection().collapse(n,1)})()
            """)
            await pause()
            require(try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger-label').textContent") as? String == "系统默认", "native inherited prefix does not retain previous font label")
            require(styleMessages == 0,"font feedback never writes note/global styles")
            await withCheckedContinuation { continuation in editor.snapshot { image in
                if let image { try? png(image,"native-font-feedback-prefix.png") };continuation.resume()
            } }
            _ = try await js(editor,"document.querySelector('.bn-editor').dispatchEvent(new KeyboardEvent('keydown',{key:'z',code:'KeyZ',keyCode:90,metaKey:true,shiftKey:true,bubbles:true,cancelable:true}))")
            await pause()
            require(try await js(editor,"document.querySelector('.fn-dock [data-group=typography] .fn-format-trigger-label').textContent") as? String == "雅痞体", "native redo restores selected font label")
            var saved: String?
            await withCheckedContinuation { continuation in editor.snapshotForClose { ok, markdown in
                require(ok,"native save/close snapshot");saved = markdown;continuation.resume()
            } }
            saved = saved ?? lastMarkdown
            require(saved?.contains("font-size:16px") == true && saved?.contains("Yuppy SC") == true,"native close snapshot retains typography")
            try saved!.write(to:base.appendingPathComponent("notes/选区保存结果.md"),atomically:true,encoding:.utf8)
            window.orderOut(nil)
            let reopened = WebEditorView(frame:CGRect(x:0,y:0,width:620,height:680))
            let second = NSWindow(contentRect:reopened.bounds,styleMask:[.titled],backing:.buffered,defer:false);second.contentView = reopened;second.orderFront(nil)
            reopened.load(markdown:try String(contentsOf:base.appendingPathComponent("notes/选区保存结果.md")))
            for _ in 0..<100 { if reopened.hasLoadedDocumentForPresentation { break };await pause(100) }
            reopened.setTextStyles(Settings.shared.textStyles(for:"TypographyFixture"));await pause(400)
            require(try await js(reopened,"document.querySelector('[data-style-type=fontSize]').textContent") as? String == "统一性与野生感", "native reload retains exact range")
            require(try await js(reopened,"getComputedStyle(document.querySelector('[data-style-type=fontSize]')).fontSize") as? String == "16px", "native reload retains selected size")
            second.orderOut(nil)
            print("PASS all native typography checks; no screen capture or system pasteboard used")
            exit(0)
        } catch { print("FAIL \(error)");exit(1) }
    }
}
