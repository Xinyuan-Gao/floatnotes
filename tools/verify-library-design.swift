// Native acceptance fixtures, compiled only in the disposable review copy.
import AppKit
import SwiftUI

@MainActor
enum LibraryDesignCheck {
    static var base: URL { LibraryInteractionCheck.base }
    static var library: NoteLibraryWindow { .shared }
    static var model: NoteLibraryModel { library.model }
    static var window: NSWindow { library.window! }
    static func run() async {
        do {
            LibraryInteractionCheck.require(Bundle.main.bundleIdentifier?.hasPrefix("com.xy.floatnotes.interactionreview.") == true
                && NoteStore.shared.root.resolvingSymlinksInPath() == base.appendingPathComponent("notes").resolvingSymlinksInPath(), "design data isolation")
            if CommandLine.arguments.contains("--design-restart") {
                LibraryInteractionCheck.require(UserDefaults.standard.string(forKey: "libraryBackground") == "21-sage-leaves", "library background survives new process")
                guard let identity = NoteStore.shared.appearanceIdentity(for: "周末去山里") else { LibraryInteractionCheck.fail("appearance fixture") }
                let stored = NoteStore.shared.appearanceOverrides(for: identity)
                LibraryInteractionCheck.require(stored?.background == "20-mist-mountains", "note paper survives new process independently")
                print("PASS design restart persistence")
                exit(0)
            }
            if CommandLine.arguments.contains("--design-localized") {
                library.show(openToday: {})
                await LibraryInteractionCheck.wait("localized library loaded") { model.loaded }
                window.appearance = NSAppearance(named: .aqua)
                window.setContentSize(NSSize(width: 490, height: 480))
                await pause()
                await LibraryInteractionCheck.screenshot("20-" + L10n.languageTag + "-normal-490")
                model.batchSelection.begin()
                model.batchSelection.toggleAll(model.visibleIDs)
                await pause()
                await LibraryInteractionCheck.screenshot("21-" + L10n.languageTag + "-selection-490")
                validateToolbar()
                print("PASS localized 490pt layout " + L10n.languageTag)
                exit(0)
            }
            // The root was asserted above; remove only this disposable test library's fixtures.
            for url in try FileManager.default.contentsOfDirectory(at: NoteStore.shared.root, includingPropertiesForKeys: nil) where url.pathExtension == "md" {
                try FileManager.default.removeItem(at: url)
            }
            UserDefaults.standard.set("none", forKey: "libraryBackground")
            library.show(openToday: {})
            await LibraryInteractionCheck.wait("empty library loaded") { model.loaded && model.notes.isEmpty }
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 490, height: 400))
            await pause()
            await LibraryInteractionCheck.screenshot("09-empty-library")
            let samples: [(String, String)] = [
                ("把日子过慢一点", "# 把日子过慢一点\n窗边的光很好，今天只做三件真正重要的事。\n\n- 整理桌面\n- 把书读完一章\n- 早点休息"),
                ("周末去山里", "# 周末去山里\n沿着溪流走，午后在山顶喝一杯热茶。\n\n![山间的晨雾](floatnotes://media/morning.png)\n\n带上相机和一本小册子。"),
                ("咖啡店的灵感", "# 咖啡店的灵感\n让界面留一点呼吸的地方，把重要的事放在眼前。"),
                ("本周的小计划", "# 本周的小计划\n- [ ] 周三把方案发给小林\n- [ ] 周五留半天做自己的小项目"),
                ("晨光与远山", "<!-- blocknote image -->\n![image](floatnotes://media/morning.png)"),
                ("读书摘录 · 关于注意力", "# 读书摘录 · 关于注意力\n专注不是把每一分钟填满，而是知道什么值得留下。"),
                ("给下个月的自己", "# 给下个月的自己\n愿你仍然保有好奇，也记得时常抬头看看天空。"),
                ("厨房里的小实验", "# 厨房里的小实验\n番茄先慢烤，再加一点橄榄油和罗勒。"),
                ("新的一页", ""),
                ("雨天散步路线", "# 雨天散步路线\n从旧书店出发，经过桥边的花店，再回家。")
            ]
            for (index, sample) in samples.enumerated() {
                try Data(sample.1.utf8).write(to: NoteStore.shared.url(for: sample.0))
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(index * 3600 + 120))], ofItemAtPath: NoteStore.shared.url(for: sample.0).path)
            }
            try createImage()
            require(NoteLibraryWindow.preview(of: "# 标题\n正文", title: "标题") == "正文", "duplicate title omitted")
            require(NoteLibraryWindow.preview(of: "") == "", "empty note has no placeholder")
            require(NoteLibraryWindow.preview(of: "<!-- blocknote image -->\n![image](x)") == L10n.text("图片笔记"), "image placeholder becomes a human summary")
            require(NoteLibraryWindow.preview(of: "---\nprivate: value\n---\n# 标题\n- [ ] 做一件事", title: "标题") == "做一件事", "metadata and markdown omitted")
            for key in PaperThemes.keys {
                require(NoteAppearance.isTextureInstalled(key) && NoteAppearance.isTextureInstalled(key + "-dark"), "light and dark texture installed " + key)
                let resolved = NoteAppearance.resolve(overrides: .init(background: key), defaults: .init(), systemDark: true, reducedTransparency: false)
                require(resolved.isDark && resolved.background == key + "-dark", "adaptive dark resolution " + key)
            }
            UserDefaults.standard.set("none", forKey: "libraryBackground")
            library.show(openToday: {})
            model.sort = .modified
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 680, height: 560))
            window.center()
            await LibraryInteractionCheck.wait("natural samples loaded") { model.loaded && model.notes.count == samples.count }
            guard let panel = NoteWindowManager.shared.open("周末去山里", focus: false, createIfMissing: false) else { LibraryInteractionCheck.fail("open sample") }
            panel.setCollapsed(false)
            await LibraryInteractionCheck.wait("sample editor loaded") { panel.editorView?.hasLoadedDocumentForPresentation == true }
            library.model.refreshOpenNotes()
            window.makeKeyAndOrderFront(nil)
            await pause()
            await LibraryInteractionCheck.screenshot("10-normal-refined")
            window.setContentSize(NSSize(width: 490, height: 480))
            await pause()
            await LibraryInteractionCheck.screenshot("11-normal-490")
            model.batchSelection.begin()
            model.batchSelection.toggle(samples[0].0)
            model.batchSelection.toggle(samples[1].0)
            await pause()
            await LibraryInteractionCheck.screenshot("12-selection-490")
            validateToolbar()
            // Deliver an actual Escape event to the active native search/selection view.
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                window.sendEvent(event)
            }
            await pause()
            require(!model.batchSelection.isSelecting, "Escape exits selection and clears checks")
            window.setContentSize(NSSize(width: 680, height: 560))
            require(await LibraryInteractionCheck.press("LibraryAppearance"), "open real library appearance popover")
            await pause()
            for key in PaperThemes.keys {
                require(await pressBackground("LibraryBackground." + key), "click native background swatch " + key)
                require(UserDefaults.standard.string(forKey: "libraryBackground") == key, "swatch persisted " + key)
                await pause()
                await LibraryInteractionCheck.screenshot("13-library-" + key)
            }
            await capturePopover("14-background-picker")
            require(await pressBackground("LibraryBackgroundReset"), "click real restore default control")
            require(UserDefaults.standard.string(forKey: "libraryBackground") == "none", "restore control persisted default")
            require(await pressBackground("LibraryBackground.21-sage-leaves"), "restore selected paper after reset")
            // Dismiss the transient panel by clicking the search field.
            await click(CGPoint(x: 110, y: 532))
            window.appearance = NSAppearance(named: .darkAqua)
            await pause()
            await LibraryInteractionCheck.screenshot("15-dark-library")
            model.batchSelection.begin()
            model.batchSelection.toggleAll(model.visibleIDs)
            window.setContentSize(NSSize(width: 490, height: 480))
            await pause()
            await LibraryInteractionCheck.screenshot("16-dark-selection-490")
            model.batchSelection.cancel()
            window.appearance = NSAppearance(named: .aqua)
            model.query = "没有这个关键词"
            await pause()
            await LibraryInteractionCheck.screenshot("17-no-matches")
            model.query = ""
            require(await LibraryInteractionCheck.press("LibrarySearch"), "focus native search field")
            sendKey(code: 125, characters: "\u{f701}")
            await pause()
            require(model.selection == model.visibleNotes.first?.id, "Down arrow selects first search result")
            sendKey(code: 36, characters: "\r")
            await pause()
            require(NoteWindowManager.shared.panel(for: samples[0].0) != nil, "Return opens keyboard-selected note")
            NoteWindowManager.shared.close(samples[0].0)
            model.batchSelection.begin()
            let openCount = NoteWindowManager.shared.openCount
            sendKey(code: 36, characters: "\r")
            await pause()
            require(NoteWindowManager.shared.openCount == openCount, "Return does not open notes during batch selection")
            model.batchSelection.cancel()
            window.orderOut(nil)
            guard let identity = NoteStore.shared.appearanceIdentity(for: "周末去山里") else { LibraryInteractionCheck.fail("paper identity") }
            let before = NoteStore.shared.appearanceOverrides(for: identity)
            for key in PaperThemes.keys {
                try NoteStore.shared.setAppearanceOverrides(.init(background: key, theme: "light"), for: identity)
                panel.appearance = NSAppearance(named: .aqua)
                panel.setFrame(NSRect(x: 310, y: 150, width: 620, height: 620), display: true)
                panel.makeKeyAndOrderFront(nil)
                await pause(0.7)
                await capture(panel, name: "18-note-" + key)
            }
            try NoteStore.shared.setAppearanceOverrides(.init(background: "20-mist-mountains", theme: "dark"), for: identity)
            panel.appearance = NSAppearance(named: .darkAqua)
            await pause(0.7)
            await capture(panel, name: "19-dark-note")
            if let anchor = panel.contentView {
                NoteActionRouter.shared.perform(.appearance, for: identity, anchor: anchor, rect: CGRect(x: 500, y: 560, width: 1, height: 1))
                await pause()
                for candidate in NSApp.windows where candidate !== panel && candidate !== window && candidate.isVisible && candidate.contentView != nil {
                    await capture(candidate, name: "22-note-paper-picker")
                }
                NoteAppearancePopover.shared.close()
            }
            require(before?.background != "20-mist-mountains", "changing library background did not change existing note")
            require(NoteStore.shared.appearanceOverrides(for: NoteStore.shared.appearanceIdentity(for: samples[0].0)!) == NoteAppearanceOverrides(), "other existing note still inherits defaults")
            UserDefaults.standard.set("none", forKey: "libraryBackground")
            await pause()
            require(UserDefaults.standard.string(forKey: "libraryBackground") == "none", "directory reset restores original default")
            UserDefaults.standard.set("21-sage-leaves", forKey: "libraryBackground")
            UserDefaults.standard.synchronize()
            NoteStore.shared.flush()
            print("PASS native library design, screenshots and persisted backgrounds")
            fflush(stdout)
            exit(0)
        } catch { LibraryInteractionCheck.fail(error.localizedDescription) }
    }
    static func require(_ value: Bool, _ label: String) { LibraryInteractionCheck.require(value, label) }
    static func pause(_ seconds: Double = 0.35) async { await LibraryInteractionCheck.pause(seconds) }
    static func click(_ point: CGPoint) async {
        if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) { NSApp.postEvent(up, atStart: false) }
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) { window.sendEvent(event) }
        }
        await pause()
    }
    static func sendKey(code: UInt16, characters: String) {
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) { window.sendEvent(event) }
    }
    static func validateToolbar() {
        let ids = ["LibrarySearch", "LibrarySelectAll", "LibrarySelectionCount", "LibraryDeleteSelected", "LibraryCancelSelection"]
        for id in ids {
            guard let view = LibraryLayoutProbe.views[id]?.value else { LibraryInteractionCheck.fail("missing layout " + id) }
            let frame = view.convert(view.bounds, to: nil)
            require(frame.minX >= 12 && frame.maxX <= window.contentView!.bounds.width - 12
                && frame.minY >= window.contentView!.bounds.height - 56
                && frame.maxY <= window.contentView!.bounds.height, "toolbar fits single row at 490pt: " + id)
        }
    }
    static func pressBackground(_ id: String) async -> Bool {
        await pause(0.1)
        guard let view = LibraryLayoutProbe.views[id]?.value, let host = view.window else { return false }
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: host.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else { return false }
        NSApp.postEvent(up, atStart: false)
        host.sendEvent(down)
        host.sendEvent(up)
        await pause(0.1)
        return true
    }
    static func capturePopover(_ name: String) async {
        for candidate in NSApp.windows where candidate !== window && candidate.isVisible && candidate.contentView != nil && candidate !== NoteWindowManager.shared.panel(for: "周末去山里") {
            await capture(candidate, name: name)
        }
    }
    static func capture(_ candidate: NSWindow, name: String) async {
        guard let view = candidate.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let png = bitmap.representation(using: .png, properties: [:]) { try? png.write(to: base.appendingPathComponent("screenshots/" + name + ".png")) }
    }
    static func createImage() throws {
        try FileManager.default.createDirectory(at: NoteStore.shared.attachmentsDir, withIntermediateDirectories: true)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 450, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        PaperThemes.draw("20-mist-mountains", dark: false, in: NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext, size: CGSize(width: 900, height: 450))
        try bitmap.representation(using: .png, properties: [:])!.write(to: NoteStore.shared.attachmentsDir.appendingPathComponent("morning.png"))
    }
}
