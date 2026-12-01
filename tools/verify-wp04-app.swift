import AppKit

@MainActor
enum WP04ApplicationCheck {
    static var prepareButtonHandler: (() -> Void)?

    static func run(_ app: AppDelegate, afterRestart: Bool) {
        let stem = "WP04_SYNTHETIC"
        let noteID = stem + "_TITLE"
        let sideID = stem + "_SIDE"
        let text = stem + "_BODY"
        let shield = MeetingPrivacyShield.shared
        let meeting = TeleprompterCoordinator.shared
        let manager = NoteWindowManager.shared
        let position = NSRect(x: 185, y: 185, width: 320, height: 320)

        if afterRestart {
            require(shield.isProtected, "protected preference restored before window presentation")
            require(manager.openCount == 0, "automatic normal-session restore did not open a note")
            require(!NSApp.windows.contains(where: { $0.isVisible && ($0 is NotePanel || $0 is AIPopupPanel) }),
                    "restart has no sensitive window first frame")
            meeting.openFromStatus()
            guard let panel = neutralPanel() else { fail("restart opens neutral protected entry") }
            require(controlCopy(panel.contentView).contains("还没有提词稿"), "restart explains the missing manuscript")
            guard let prepare = button(in: panel, matching: "我已停止共享和录制 · 准备提词稿"),
                  let end = button(in: panel, matching: "已停止共享和录制 · 结束保护") else {
                fail("empty protection card exposes preparation and exit")
            }
            let preparedID = "TeleprompterPreparation"
            require(!NSApp.windows.contains(where: { $0.identifier?.rawValue == preparedID && $0.isVisible }),
                    "preparation stays hidden until explicit card consent")
            prepare.performClick(nil)
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == preparedID && $0.isVisible }) else {
                fail("empty protection card opens preparation on explicit consent")
            }
            require(shield.isProtected && manager.openCount == 0, "blank preparation keeps ordinary windows shielded")
            window.performClose(nil)
            guard let returned = neutralPanel(),
                  let recoveredExit = button(in: returned, matching: end.title) else { fail("closing preparation returns to an actionable card") }
            recoveredExit.performClick(nil)
            require(!shield.isProtected && manager.openCount == 0 && neutralPanel() == nil,
                    "ending protection from the card does not reopen earlier windows")
            print("PASS production process restart and explicit return to ordinary entry")
            exit(0)
        }

        require(!shield.isProtected, "clean preference starts with normal editor availability")
        Settings.shared.aiEnabled = true
        guard let note = manager.open(noteID, focus: false, prefill: text),
              let side = manager.open(sideID, focus: false, prefill: text, edgeFrame: position),
              let identity = note.noteAppearanceIdentity else { fail("fixture note identity") }
        AIPopupPanel.show(title: stem + "_AI", context: text, prompts: [], actions: [])
        CaptureToast.shared.show(stem + "_TOAST")
        let ai = NSApp.windows.first(where: { $0 is AIPopupPanel && $0.isVisible })
        let toast = CaptureToast.shared.panel
        require(note.isVisible && side.isVisible && side.isInEdgePage && ai != nil && toast?.isVisible == true,
                "ordinary note, side-page note, AI and toast start visible")
        let initialMenu = NSMenu()
        app.menuNeedsUpdate(initialMenu)
        require(initialMenu.items.contains(where: { $0.title.hasPrefix("紧急隐藏") }), "status menu exposes emergency action")

        meeting.openNote(identity)
        require(shield.isProtected, "new session engages shared privacy gate")
        require([note, side, ai, toast].compactMap { $0 }.allSatisfy {
            !$0.isVisible && $0.title.isEmpty && $0.isAccessibilityHidden() && $0.animationBehavior == .none
        }, "existing note, side-page, AI and notification ordered out synchronously with title and AX redaction")
        require(!EdgeTabs.shared.hasLauncher && EdgeTabs.shared.isEmergencyHidden, "side surfaces suppressed")
        guard let protected = neutralPanel() else { fail("protected placeholder shown") }
        let plainCopy = controlCopy(protected.contentView)
        require(plainCopy.contains("保护中") && plainCopy.contains("独立设备") && !plainCopy.contains(stem),
                "neutral copy contains an actionable safe route")
        require(protected.contentView?.subviews.isEmpty == false, "neutral placeholder has local accessible content")

        note.updateNoteID(stem + "_RENAMED_AFTER_PROTECTION")
        require(note.title.isEmpty && note.isAccessibilityHidden() && !note.isVisible,
                "late NotePanel rename does not recreate a protected window title")
        note.updateNoteID(noteID)

        let blockedID = stem + "_BLOCKED"
        require(manager.open(blockedID) == nil && !FileManager.default.fileExists(atPath: NoteStore.shared.url(for: blockedID).path),
                "note creation gated before file and view creation")
        AIPopupPanel.show(title: blockedID, context: text, prompts: [], actions: [])
        CaptureToast.shared.show(blockedID)
        require(!NSApp.windows.contains(where: { $0.isVisible && ($0 is AIPopupPanel || $0.title.contains(stem)) }),
                "new AI and toast entry paths suppressed")

        let raw = MeetingSensitiveWindow(contentRect: position, styleMask: [.titled], backing: .buffered, defer: false)
        raw.title = blockedID
        raw.contentView?.addSubview(NSTextField(labelWithString: text))
        raw.makeKeyAndOrderFront(nil)
        raw.orderFrontRegardless()
        raw.order(.above, relativeTo: 0)
        require(!raw.isVisible && raw.title.isEmpty && raw.isAccessibilityHidden(),
                "actual base window first presentation entry points redact and refuse")

        let alert = NSAlert()
        alert.messageText = blockedID
        require(alert.runMeetingSensitiveModal() == .cancel && !alert.window.isVisible,
                "sensitive modal early guard")
        let protectedMenu = NSMenu()
        app.menuNeedsUpdate(protectedMenu)
        require(!protectedMenu.items.contains(where: {
            $0.title.contains(stem) || $0.title == "笔记目录" || $0.title.contains("最近")
        }), "protected status menu contains zero note entries")

        guard let consent = controls(protected.contentView).compactMap({ $0 as? NSButton })
            .first(where: { $0.title.contains("停止共享和录制") }) else { fail("explicit authoring affordance exists") }
        consent.performClick(nil)
        require(NSApp.windows.contains(where: { $0.isVisible && $0.identifier?.rawValue == "TeleprompterPreparation" }),
                "only explicit off-share approval mounts the local preparation window")
        require(!note.isVisible && !side.isVisible && shield.isProtected, "ordinary surfaces remain protected during preparation")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let preparationHandler = prepareButtonHandler else { fail("isolated preparation handler unavailable") }
            prepareButtonHandler = nil
            preparationHandler()
            require(!NSApp.windows.contains(where: {
                $0.isVisible && $0.identifier?.rawValue == "TeleprompterPreparation"
            }), "production preparation handler closes the sensitive authoring window before verification")
            verifyWindowRoute(panel: protected, syntheticBody: text)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            require(!protected.isVisible && !note.isVisible && !side.isVisible && protected.contentView == nil,
                    "active Space boundary removes local body without reopening original surfaces")
            require(!NSApp.windows.contains(where: { $0.isVisible && $0.identifier?.rawValue == "TeleprompterPreparation" }),
                    "protection keeps preparation closed after the scope boundary")
            finish(app, meeting: meeting, shield: shield, note: note, side: side, protectedMenu: protectedMenu)
        }
    }

    static func finish(_ app: AppDelegate, meeting: TeleprompterCoordinator, shield: MeetingPrivacyShield,
                       note: NotePanel, side: NotePanel, protectedMenu: NSMenu) {
        meeting.openFromStatus()
        require(neutralPanel() != nil, "boundary resumes safe placeholder only")
        let emergency = protectedMenu.items.first(where: { $0.title.hasPrefix("紧急隐藏") })
        guard let action = emergency?.action else { fail("emergency has a status action") }
        require(NSApp.sendAction(action, to: app, from: emergency), "emergency menu dispatch")
        require(neutralPanel() == nil && shield.isProtected && !note.isVisible && !side.isVisible,
                "emergency status action immediately closes all privacy surfaces")
        NoteStore.shared.flush()
        Settings.shared.launchBehavior = "restore"
        UserDefaults.standard.synchronize()
        print("PASS production protected entry, first-frame gates, status policy, scope boundary and emergency")
        exit(0)
    }

    static func verifyWindowRoute(panel: TeleprompterPanel, syntheticBody: String) {
        guard let preflight = NSApp.windows.first(where: { $0 is TeleprompterVerificationPanel && $0.isVisible }),
              let route = controls(preflight.contentView).compactMap({ $0 as? NSPopUpButton })
                .first(where: { $0.itemTitles.contains("单独窗口或标签页") }),
              let show = button(in: preflight, matching: "显示测试卡") else { fail("verification routes are visible") }
        route.selectItem(withTitle: "单独窗口或标签页")
        _ = route.sendAction(route.action, to: route.target)
        require(show.isEnabled, "selected window route can start synthetic test")
        show.performClick(nil)
        require(panel.isShowingTestCard, "production card is visible")
        let number = panel.windowNumber
        let frame = panel.frame
        require(!controlCopy(panel.contentView).contains(syntheticBody) && panel.level == .floating,
                "test card contains no manuscript and uses floating level")
        guard let realtime = button(in: preflight, matching: "实时画面未出现测试卡"),
              let recording = button(in: preflight, matching: "回看录制未出现测试卡"),
              let confirm = button(in: preflight, matching: "进入本地提词") else { fail("receiver evidence controls exist") }
        require(!confirm.isEnabled, "neither approval starts local prompt")
        realtime.performClick(nil)
        require(!confirm.isEnabled && panel.isShowingTestCard, "one approval leaves neutral test card")
        recording.performClick(nil)
        require(confirm.isEnabled, "second approved check enables prompt")
        confirm.performClick(nil)
        let body = controls(panel.contentView).compactMap { $0 as? NSTextView }.first
        require(panel.isVisible && panel.windowNumber == number && panel.frame == frame && panel.level == .floating &&
                body?.isEditable == false && body?.string.contains(syntheticBody) == true &&
                controlCopy(panel.contentView).contains("本地提词"),
                "production coordinator mounts read-only local prompt at the verified native window geometry")
    }

    static func button(in window: NSWindow, matching title: String) -> NSButton? {
        controls(window.contentView).compactMap { $0 as? NSButton }.first(where: { $0.title == title })
    }

    static func neutralPanel() -> TeleprompterPanel? {
        NSApp.windows.compactMap { $0 as? TeleprompterPanel }.first(where: \.isVisible)
    }

    static func controls(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { controls($0) }
    }

    static func controlCopy(_ view: NSView?) -> String {
        controls(view).compactMap {
            if let field = $0 as? NSTextField { return field.stringValue }
            return ($0 as? NSButton)?.title
        }.joined(separator: "\n")
    }

    static func require(_ condition: Bool, _ label: String) {
        guard condition else { fail(label) }
        print("PASS " + label)
    }

    static func fail(_ label: String) -> Never {
        print("FAIL " + label)
        exit(3)
    }
}
