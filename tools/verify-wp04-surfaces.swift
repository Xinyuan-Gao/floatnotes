import AppKit

@main
struct TeleprompterSurfaceVerification {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let initialFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let screen = NSScreen.screens.first!
        let frame = TeleprompterPanel.safeFrame(on: screen)!
        let panel = TeleprompterPanel()
        panel.showProtection()
        precondition(panel.title == "会议提词" && panel.contentView != nil)
        precondition(labels(in: panel.contentView).contains("保护中"))
        precondition(panel.animationBehavior == .none && panel.level == .floating)
        precondition(panel.styleMask.contains(.nonactivatingPanel) && !panel.canBecomeMain && !panel.isKeyWindow)

        var preparationCount = 0
        panel.showProtection(onPrepare: { preparationCount += 1 })
        let prepare = buttons(in: panel.contentView).first {
            $0.title == "我已停止共享和录制 · 准备提词稿"
        }!
        precondition(labels(in: panel.contentView).contains { $0.contains("准备稿件时，内容会显示在本机桌面") })
        prepare.performClick(nil)
        prepare.performClick(nil)
        precondition(preparationCount == 1 && panel.contentView == nil && !panel.isVisible)
        var retries = 0
        var exitCount = 0
        panel.showProtection(message: "共享核验尚未完成。", onVerify: { retries += 1 }, onEnd: { exitCount += 1 })
        panel.contentView!.layoutSubtreeIfNeeded()
        let retry = buttons(in: panel.contentView).first { $0.title == "重新核验共享…" }!
        let exit = buttons(in: panel.contentView).first { $0.title == "已停止共享和录制 · 结束保护" }!
        precondition([retry, exit].allSatisfy { panel.contentView!.bounds.contains($0.convert($0.bounds, to: panel.contentView)) })
        retry.performClick(nil)
        exit.performClick(nil)
        precondition(retries == 1 && exitCount == 0 && !panel.isVisible)
        panel.showProtection(onEnd: { exitCount += 1 })
        buttons(in: panel.contentView).first { $0.title == "已停止共享和录制 · 结束保护" }!.performClick(nil)
        precondition(exitCount == 1 && panel.contentView == nil)
        var requestedHide = false
        var stillVerified = true
        let secrets = ["DUAL-RECEIVER-FIXTURE-FIRST", "DUAL-RECEIVER-FIXTURE-SECOND"]
        precondition(!panel.showLocal(frame: frame, pathLabel: "共享其他屏幕", cards: secrets, mayRender: { true }, onHide: {}))
        precondition(panel.contentView == nil)
        precondition(panel.showTestCard(frame: frame))
        let number = panel.windowNumber
        precondition(number > 0 && panel.frame == frame && panel.screen == screen)
        precondition(textFields(in: panel.contentView).isEmpty)
        precondition(labels(in: panel.contentView).contains("共享核验测试卡"))
        precondition(allAccessibilityStrings(in: panel.contentView).joined().contains("共享核验测试卡"))
        precondition(!allAccessibilityStrings(in: panel.contentView).joined().contains(secrets[0]))

        precondition(panel.showLocal(frame: frame, pathLabel: "共享其他屏幕", cards: secrets,
                                     mayRender: { stillVerified }, onHide: { requestedHide = true }))
        precondition(panel.windowNumber == number && panel.frame == frame && panel.screen == screen)
        precondition(panel.level == .floating && !panel.isKeyWindow)
        panel.contentView!.layoutSubtreeIfNeeded()
        let scroll = descendants(panel.contentView).compactMap { $0 as? NSScrollView }.first!
        precondition(scroll.frame.height >= frame.height * 0.25 && scroll.frame.width >= frame.width * 0.8)
        let body = textFields(in: panel.contentView).first!
        precondition(!body.isEditable && !body.isSelectable && body.string == secrets[0])
        precondition(labels(in: panel.contentView).contains("本地提词 · 共享其他屏幕"))
        buttons(in: panel.contentView).first(where: { $0.title == "下一条" })!.performClick(nil)
        precondition(body.string == secrets[1])
        buttons(in: panel.contentView).first(where: { $0.title == "上一条" })!.performClick(nil)
        precondition(body.string == secrets[0])
        buttons(in: panel.contentView).first(where: { $0.title == "键盘操作" })!.performClick(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        precondition(panel.isKeyWindow, "Explicit keyboard operation must enable the nonactivating panel's keyboard.")
        let rightArrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: number, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: false, keyCode: 124)!
        panel.sendEvent(rightArrow)
        precondition(body.string == secrets[1])
        buttons(in: panel.contentView).first(where: { $0.title == "上一条" })!.performClick(nil)
        stillVerified = false
        buttons(in: panel.contentView).first(where: { $0.title == "下一条" })!.performClick(nil)
        precondition(requestedHide && !panel.isVisible && body.string.isEmpty && panel.contentView == nil)
        panel.showProtection()
        precondition(!allAccessibilityStrings(in: panel.contentView).joined().contains(secrets[0]))
        precondition(!allAccessibilityStrings(in: panel.contentView).joined().contains(secrets[1]))
        panel.conceal()
        precondition(!panel.isVisible && panel.contentView == nil)
        precondition(initialFrontmost == NSWorkspace.shared.frontmostApplication?.processIdentifier)
        print("PASS native prompt window: passive placement, same window/frame/screen/level, safe accessibility tree, readonly navigation, synchronous revocation")

        var began = false
        var confirmed = false
        let preflight = TeleprompterVerificationPanel(displays: [.init(id: 11, name: "屏幕 1"),
                                                                .init(id: 12, name: "屏幕 2")],
                                                      selectedDisplayID: 12,
                                                      onBegin: { route, id, shared in
                                                          began = route == .otherDisplay && id == 12 && shared == 11
                                                      },
                                                      onConfirm: { live, recording in confirmed = live && recording },
                                                      onCancel: {})
        preflight.showRoutes()
        let chooser = popups(in: preflight.contentView).first!
        let placementAction = buttons(in: preflight.contentView).first(where: { $0.title == "显示测试卡" })!
        precondition(!placementAction.isEnabled)
        chooser.selectItem(withTitle: "共享其他屏幕")
        _ = chooser.target?.perform(chooser.action, with: chooser)
        precondition(!placementAction.isEnabled)
        let sharedSource = popups(in: preflight.contentView)[2]
        sharedSource.selectItem(withTitle: "屏幕 2")
        _ = sharedSource.target?.perform(sharedSource.action, with: sharedSource)
        precondition(!placementAction.isEnabled)
        sharedSource.selectItem(withTitle: "屏幕 1")
        _ = sharedSource.target?.perform(sharedSource.action, with: sharedSource)
        precondition(placementAction.isEnabled)
        placementAction.performClick(nil)
        precondition(began)
        precondition(preflight.showReceiverCheck(pathLabel: "共享其他屏幕", testCardFrame: frame))
        precondition(!preflight.frame.intersects(frame))
        let checks = buttons(in: preflight.contentView).filter { $0.identifier?.rawValue.hasPrefix("TeleprompterReceiverCheck") == true }
        precondition(checks.count == 2)
        let confirm = buttons(in: preflight.contentView).first(where: { $0.title == "进入本地提词" })!
        precondition(!confirm.isEnabled)
        checks[0].performClick(nil)
        precondition(!confirm.isEnabled)
        checks[1].performClick(nil)
        precondition(confirm.isEnabled)
        confirm.performClick(nil)
        precondition(confirmed)
        preflight.conceal()
        precondition(!preflight.isVisible && preflight.contentView == nil)
        print("PASS native verification: explicit route and display, live plus recording, neither checkbox alone permits entry")
    }

    @MainActor static func descendants(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap(descendants)
    }

    @MainActor static func labels(in root: NSView?) -> [String] {
        descendants(root).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    @MainActor static func textFields(in root: NSView?) -> [NSTextView] {
        descendants(root).compactMap { $0 as? NSTextView }
    }

    @MainActor static func buttons(in root: NSView?) -> [NSButton] {
        descendants(root).compactMap { $0 as? NSButton }
    }

    @MainActor static func popups(in root: NSView?) -> [NSPopUpButton] {
        descendants(root).compactMap { $0 as? NSPopUpButton }
    }

    @MainActor static func allAccessibilityStrings(in root: NSView?) -> [String] {
        descendants(root).flatMap { view in
            [view.accessibilityLabel(), view.accessibilityTitle(), view.accessibilityValue() as? String].compactMap { $0 }
        }
    }
}
