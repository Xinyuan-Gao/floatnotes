import AppKit

extension EdgeEarStyle {
    var localizedTitle: String {
        switch self {
        case .tornPaper: return L10n.text("手撕彩纸")
        case .ribbonBookmark: return L10n.text("燕尾书签")
        case .watercolorXuan: return L10n.text("水彩宣纸")
        case .jadePlaque: return L10n.text("温润玉牌")
        }
    }
}

extension EdgeAIActionConfig.Preset {
    var localizedTitle: String {
        switch self {
        case .summarize: return L10n.text("提炼要点")
        case .translate: return L10n.text("翻译")
        case .custom: return L10n.text("自定义指令")
        }
    }
}

extension EdgeTabs {
    private final class MenuCommand: NSObject {
        private let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func invoke() { action() }
    }

    func showTabMenu(_ identity: NoteAppearanceIdentity, anchor: NSView, event: NSEvent) {
        guard let title = NoteStore.shared.resolveAppearanceIdentity(identity),
              let item = item(for: identity), item.tabKind == .note else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let scope = NSMenuItem(title: L10n.text("\(title) · 仅这篇"), action: nil, keyEquivalent: "")
        scope.isEnabled = false
        menu.addItem(scope)
        menu.addItem(.separator())
        menu.addItem(command(L10n.text("管理侧边索引标签…")) { [weak anchor] in
            if let anchor { self.configure(identity, anchor: anchor) }
        })
        MainActor.assumeIsolated {
            if let scope = appScopeMenu(for: identity) { menu.addItem(scope) }
        }
        menu.addItem(command(item.preferredEdge == .left ? L10n.text("移到右边缘") : L10n.text("移到左边缘")) {
            guard var updated = self.item(for: identity),
                  NoteStore.shared.resolveAppearanceIdentity(identity) != nil else { return }
            updated.preferredEdge = updated.preferredEdge == .left ? .right : .left
            updated.orderIndex = self.nextOrder(on: updated.displayKey, edge: updated.preferredEdge)
            self.updateItem(updated)
        })
        menu.addItem(command(L10n.text("向上调整一位")) { self.moveItem(identity, by: -1) })
        menu.addItem(command(L10n.text("向下调整一位")) { self.moveItem(identity, by: 1) })
        menu.addItem(command(L10n.text("撕出为自由浮窗")) { self.detach(identity) })
        menu.addItem(command(L10n.text("取消侧边索引标签")) { self.removeConfiguredTab(identity) })
        menu.addItem(.separator())
        menu.addItem(newAIActionMenuItem())
        menu.addItem(earStyleMenu())
        menu.addItem(earPresentationMenu())
        menu.addItem(command(isArranging ? L10n.text("结束调整标签位置") : L10n.text("调整标签位置")) { self.setArranging(!self.isArranging) })
        withMenuTracking { NSMenu.popUpContextMenu(menu, with: event, for: anchor) }
    }

    @MainActor func showAIActionMenu(_ item: EdgeTabItem, anchor: NSView, event: NSEvent) {
        guard MeetingPrivacyShield.allowsSensitivePresentation, let current = self.item(for: item.identity),
              current.tabID == item.tabID, let action = current.aiAction else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: L10n.text("\(current.label) · \(action.preset.localizedTitle)"),
                               action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        menu.addItem(command(L10n.text("编辑 AI 动作耳…")) { [weak anchor] in
            self.configureAIAction(current, anchor: anchor)
        })
        if let scope = appScopeMenu(for: current.identity) { menu.addItem(scope) }
        let otherSide = current.preferredEdge == .left ? EdgeTabSide.right : .left
        menu.addItem(command(otherSide == .left ? L10n.text("移到左边缘") : L10n.text("移到右边缘")) {
            guard var updated = self.item(for: current.identity), updated.tabID == current.tabID else { return }
            updated.preferredEdge = otherSide
            updated.orderIndex = self.nextOrder(on: updated.displayKey, edge: otherSide)
            self.updateItem(updated)
        })
        for (offset, caption) in [(-1, L10n.text("向上调整一位")), (1, L10n.text("向下调整一位"))] {
            menu.addItem(command(caption) {
                guard self.item(for: current.identity)?.tabID == current.tabID else { return }
                self.moveItem(current.identity, by: offset)
            })
        }
        menu.addItem(command(L10n.text("删除 AI 动作耳")) {
            self.removeAIAction(current.identity, expectedTabID: current.tabID)
        })
        menu.addItem(.separator())
        menu.addItem(newAIActionMenuItem())
        menu.addItem(earStyleMenu())
        menu.addItem(earPresentationMenu())
        withMenuTracking { NSMenu.popUpContextMenu(menu, with: event, for: anchor) }
    }

    func showOverflow(_ column: Column, anchor: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in column.overflow {
            if item.tabKind == .aiAction {
                menu.addItem(command(L10n.text("\(item.label) · AI 动作耳")) { [weak anchor] in
                    MainActor.assumeIsolated { self.configureAIAction(item, anchor: anchor) }
                })
            } else {
                let title = itemTitle(item.tabID) ?? item.label
                menu.addItem(command(title) { self.lock(Target(tabID: item.tabID, displayKey: column.displayKey)) })
            }
        }
        withMenuTracking { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: anchor) }
    }

    func settingsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(newAIActionMenuItem())
        menu.addItem(command(L10n.text("展开或收起侧页（⌃⌥⌘.）")) { self.shortcut() })
        menu.addItem(command(isArranging ? L10n.text("结束调整标签位置") : L10n.text("调整标签位置")) { self.setArranging(!self.isArranging) })
        let click = command(L10n.text("仅点击展开")) { self.toggleClickOnly() }
        click.state = preferences?.triggerMode == .clickOnly ? .on : .off
        menu.addItem(click)
        let compact = command(L10n.text("极简色条")) { self.toggleCompact() }
        compact.state = preferences?.compactTabs == true ? .on : .off
        menu.addItem(compact)
        menu.addItem(command(currentAppIsPaused ? L10n.text("恢复当前 App 的标签") : L10n.text("暂停当前 App 的标签")) {
            self.togglePauseCurrentApp()
        })
        menu.addItem(command(isEmergencyHidden ? L10n.text("恢复侧边标签") : L10n.text("紧急隐藏侧边标签")) {
            self.setEmergencyHidden(!self.isEmergencyHidden)
        })
        menu.addItem(.separator())
        let launcher = NSMenuItem(title: L10n.text("悬浮球整合模式"), action: nil, keyEquivalent: "")
        let modes = NSMenu()
        modes.autoenablesItems = false
        for (mode, title) in [(EdgeFloatingBallMode.dockedTail, L10n.text("收编为全局耳")),
                              (.independent, L10n.text("保留独立悬浮球")), (.hidden, L10n.text("隐藏"))] {
            let item = command(title) { self.setBallMode(mode) }
            item.state = preferences?.ballMode == mode ? .on : .off
            modes.addItem(item)
        }
        launcher.submenu = modes
        menu.addItem(launcher)
        menu.addItem(earStyleMenu())
        menu.addItem(earPresentationMenu())
        MainActor.assumeIsolated {
            if let hidden = applicationHiddenTabsMenu() { menu.addItem(hidden) }
        }
        return menu
    }

    @MainActor func appScopeMenu(for identity: NoteAppearanceIdentity) -> NSMenuItem? {
        guard MeetingPrivacyShield.allowsSensitivePresentation, let tab = item(for: identity),
              tab.isAvailableInRail,
              tab.tabKind == .aiAction || NoteStore.shared.resolveAppearanceIdentity(identity) != nil else { return nil }
        let root = NSMenuItem(title: L10n.text("显示范围"), action: nil, keyEquivalent: "")
        let choices = NSMenu()
        choices.autoenablesItems = false
        let global = command(L10n.text("全局显示（默认）")) { self.changeAppScope(of: tab) { _ in [] } }
        global.state = tab.boundAppBundleIDs.isEmpty ? .on : .off
        choices.addItem(global)

        let current = activeContextBundleID.map { (id: $0, name: Self.applicationName(for: $0)) }
        if let current {
            let only = command(L10n.text("仅在「\(current.name)」显示")) {
                self.changeAppScope(of: tab) { _ in [current.id] }
            }
            only.state = tab.boundAppBundleIDs == [current.id] ? .on : .off
            choices.addItem(only)
        } else {
            choices.addItem(Self.noExternalApplicationItem())
        }

        if !tab.boundAppBundleIDs.isEmpty {
            choices.addItem(.separator())
            for id in tab.boundAppBundleIDs {
                let bound = command(Self.applicationName(for: id)) {
                    self.changeAppScope(of: tab) { current in current.filter { $0 != id } }
                }
                bound.state = .on
                bound.toolTip = L10n.text("移除此应用绑定")
                choices.addItem(bound)
            }
            if let current, !tab.boundAppBundleIDs.contains(current.id) {
                choices.addItem(command(L10n.text("同时在「\(current.name)」显示")) {
                    self.changeAppScope(of: tab) { $0 + [current.id] }
                })
            }
            choices.addItem(command(L10n.text("清除全部应用绑定（恢复全局）")) {
                self.changeAppScope(of: tab) { _ in [] }
            })
        }
        root.submenu = choices
        return root
    }

    @MainActor func applicationHiddenTabsMenu() -> NSMenuItem? {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return nil }
        let hidden = NSMenu()
        hidden.autoenablesItems = false
        for tab in applicationHiddenItems {
            let title: String
            if tab.tabKind == .aiAction {
                title = L10n.text("\(tab.label) · AI 动作耳")
            } else if let note = NoteStore.shared.resolveAppearanceIdentity(tab.identity) {
                title = note
            } else {
                continue
            }
            let appNames = tab.boundAppBundleIDs.map(Self.applicationName(for:)).joined(separator: " · ")
            let entry = NSMenuItem(title: L10n.text("\(title) · 绑定到 \(appNames)"), action: nil, keyEquivalent: "")
            let actions = NSMenu()
            actions.autoenablesItems = false
            if tab.tabKind == .aiAction {
                actions.addItem(command(L10n.text("编辑 AI 动作耳…")) { self.configureAIAction(tab) })
                if let scope = appScopeMenu(for: tab.identity) { actions.addItem(scope) }
            } else {
                actions.addItem(command(L10n.text("打开笔记")) { self.openApplicationHiddenTab(tab) })
            }
            actions.addItem(command(L10n.text("恢复为全局显示")) { self.changeAppScope(of: tab) { _ in [] } })
            entry.submenu = actions
            hidden.addItem(entry)
        }
        guard !hidden.items.isEmpty else { return nil }
        let root = NSMenuItem(title: L10n.text("因应用绑定隐藏的标签"), action: nil, keyEquivalent: "")
        root.submenu = hidden
        return root
    }

    private func changeAppScope(of tab: EdgeTabItem, edit: ([String]) -> [String]) {
        guard let current = item(for: tab.identity), current.tabID == tab.tabID else { return }
        setAppBindings(edit(current.boundAppBundleIDs), for: tab.identity, expectedTabID: tab.tabID)
    }

    @MainActor private func openApplicationHiddenTab(_ tab: EdgeTabItem) {
        guard MeetingPrivacyShield.allowsSensitivePresentation,
              let current = item(for: tab.identity), current.tabID == tab.tabID,
              let title = NoteStore.shared.resolveAppearanceIdentity(tab.identity) else { return }
        let manager = NoteWindowManager.shared
        if let panel = manager.panel(for: title), panel.noteAppearanceIdentity != tab.identity { return }
        manager.open(title, createIfMissing: false)
    }

    private static func applicationName(for bundleID: String) -> String {
        let workspace = NSWorkspace.shared
        if let name = workspace.runningApplications.first(where: {
            EdgeTabItem.canonicalAppBundleID($0.bundleIdentifier) == bundleID
        })?.localizedName, !name.isEmpty { return name }
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        if let bundle = Bundle(url: url) {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = bundle.object(forInfoDictionaryKey: key) as? String, !name.isEmpty { return name }
            }
        }
        return bundleID
    }

    @MainActor private static func noExternalApplicationItem() -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text("没有可绑定的外部应用"), action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func earStyleMenu() -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text("标签材质"), action: nil, keyEquivalent: "")
        let choices = NSMenu()
        choices.autoenablesItems = false
        for style in EdgeEarStyle.allCases {
            let option = command(style.localizedTitle) { self.setEarStyle(style) }
            option.state = preferences?.earStyle == style ? .on : .off
            choices.addItem(option)
        }
        item.submenu = choices
        return item
    }

    func earPresentationMenu() -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text("边签形态"), action: nil, keyEquivalent: "")
        let choices = NSMenu()
        choices.autoenablesItems = false
        for presentation in EdgeEarPresentation.allCases {
            let option = command(presentation.localizedTitle) { self.setEarPresentation(presentation) }
            option.state = (preferences?.earPresentation ?? .verticalSpine) == presentation ? .on : .off
            choices.addItem(option)
        }
        item.submenu = choices
        return item
    }

    func configure(_ identity: NoteAppearanceIdentity, anchor: NSView) {
        let existing = item(for: identity)
        guard existing?.tabKind != .aiAction, let title = NoteStore.shared.resolveAppearanceIdentity(identity),
              let original = existing ?? optionsFor(identity, at: NSEvent.mouseLocation, title: title) else {
            CaptureToast.shared.show(L10n.text("当前屏幕没有可保存的侧边位置"), accent: .systemOrange)
            return
        }
        let dialog = NSAlert()
        let existed = existing != nil
        dialog.messageText = existed ? L10n.text("管理侧边索引标签") : L10n.text("设为侧边索引标签")
        dialog.informativeText = L10n.text("\(title) · 仅这篇")
        dialog.addButton(withTitle: existed ? L10n.text("保存") : L10n.text("设为标签"))
        dialog.addButton(withTitle: L10n.text("取消"))
        if existed { dialog.addButton(withTitle: L10n.text("取消标签")) }

        let editor = NSTextField(string: original.label)
        editor.widthAnchor.constraint(equalToConstant: 168).isActive = true
        editor.placeholderString = L10n.text("2–4 字或一个 Emoji")
        let sides = NSSegmentedControl(labels: [L10n.text("左边缘"), L10n.text("右边缘")], trackingMode: .selectOne, target: nil, action: nil)
        sides.selectedSegment = original.preferredEdge == .left ? 0 : 1
        let source = NSPopUpButton()
        source.addItems(withTitles: [L10n.text("自动取纸纹主色"), L10n.text("自定义色值")])
        if case .custom = original.colorToken { source.selectItem(at: 1) }
        let color = NSTextField(string: Self.hex(itemColor(original)))
        color.widthAnchor.constraint(equalToConstant: 82).isActive = true
        color.placeholderString = "#RRGGBB"
        color.toolTip = L10n.text("选择自定义颜色后使用此色值")
        let scope = MainActor.assumeIsolated { Self.scopeFields(for: original, currentApp: activeContextBundleID) }
        let presentations = EdgeEarPresentation.allCases
        let initialPresentation = preferences?.earPresentation ?? .verticalSpine
        let presentationPicker = NSPopUpButton()
        presentationPicker.addItems(withTitles: presentations.map(\.localizedTitle))
        presentationPicker.selectItem(at: presentations.firstIndex(of: initialPresentation) ?? 0)
        presentationPicker.setAccessibilityLabel(L10n.text("边签形态"))
        let changePresentation = MenuCommand { [weak self, weak presentationPicker] in
            guard let self, let presentationPicker,
                  presentations.indices.contains(presentationPicker.indexOfSelectedItem) else { return }
            if !self.setEarPresentation(presentations[presentationPicker.indexOfSelectedItem]) {
                let current = self.preferences?.earPresentation ?? .verticalSpine
                presentationPicker.selectItem(at: presentations.firstIndex(of: current) ?? 0)
            }
        }
        presentationPicker.target = changePresentation
        presentationPicker.action = #selector(MenuCommand.invoke)
        presentationPicker.item(at: 0)?.representedObject = changePresentation
        let view = NSStackView(views: [Self.row(L10n.text("简称"), [editor]), Self.row(L10n.text("边缘"), [sides]),
                                       Self.row(L10n.text("颜色"), [source, color]), scope.view,
                                       Self.row(L10n.text("边签形态（全局）"), [presentationPicker])])
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 9
        view.edgeInsets = NSEdgeInsets(top: 12, left: 0, bottom: 5, right: 0)
        view.frame.size = view.fittingSize
        dialog.accessoryView = view
        dialog.window.initialFirstResponder = editor

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn || response == .alertThirdButtonReturn,
                  MeetingPrivacyShield.allowsSensitivePresentation, !NoteWindowManager.shared.isTrackingWindowGeometry,
                  NoteStore.shared.resolveAppearanceIdentity(identity) != nil else { return }
            let latest = self.item(for: identity)
            guard latest?.tabID == existing?.tabID else {
                CaptureToast.shared.show(L10n.text("这枚标签已被移除或替换。请重新打开菜单。"), accent: .systemOrange)
                return
            }
            if response == .alertThirdButtonReturn {
                self.removeConfiguredTab(identity)
                return
            }
            let label = editor.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard EdgeTabItem.isValidLabel(label) else {
                CaptureToast.shared.show(L10n.text("请输入 2–4 字简称或一个 Emoji"), accent: .systemOrange)
                return
            }
            var draft = latest ?? original
            draft.label = label
            if source.indexOfSelectedItem == 0 {
                draft.colorToken = .autoFromBackground
            } else if let chosen = Self.color(hex: color.stringValue.trimmingCharacters(in: .whitespaces)) {
                draft.colorToken = .custom(Self.hex(chosen))
            } else {
                CaptureToast.shared.show(L10n.text("请输入 #RRGGBB 格式的颜色"), accent: .systemOrange)
                return
            }
            let edge: EdgeTabSide = sides.selectedSegment == 0 ? .left : .right
            if edge != draft.preferredEdge {
                draft.preferredEdge = edge
                draft.orderIndex = self.nextOrder(on: draft.displayKey, edge: edge)
            }
            if let bindings = MainActor.assumeIsolated({ scope.selectedBindings }) {
                draft.boundAppBundleIDs = bindings
            }
            self.updateItem(draft)
        }
        if let parent = anchor.window, parent.canBecomeKey, parent.attachedSheet == nil {
            dialog.beginMeetingSensitiveSheet(for: parent, completion: finish)
        } else {
            withMenuTracking { finish(dialog.runMeetingSensitiveModal()) }
        }
    }

    private func newAIActionMenuItem() -> NSMenuItem {
        command(L10n.text("新建 AI 动作耳…")) {
            MainActor.assumeIsolated { self.configureAIAction() }
        }
    }

    @MainActor func configureAIAction(_ item: EdgeTabItem? = nil, anchor: NSView? = nil) {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !isArranging else { return }
        let existing: EdgeTabItem?
        if let item {
            guard let current = self.item(for: item.identity), current.tabID == item.tabID,
                  current.tabKind == .aiAction else { return }
            existing = current
        } else {
            existing = nil
        }
        guard let original = existing ?? optionsForAction(at: NSEvent.mouseLocation) else {
            CaptureToast.shared.show(L10n.text("当前屏幕没有可保存的侧边位置"), accent: .systemOrange)
            return
        }
        let dialog = NSAlert()
        dialog.messageText = existing == nil ? L10n.text("新建 AI 动作耳") : L10n.text("编辑 AI 动作耳")
        dialog.informativeText = L10n.text("拖入素材后，先核对发送预览，再决定是否发送。")
        dialog.addButton(withTitle: L10n.text("保存"))
        dialog.addButton(withTitle: L10n.text("取消"))

        let label = NSTextField(string: original.label)
        label.placeholderString = L10n.text("2–4 字或一个 Emoji")
        label.widthAnchor.constraint(equalToConstant: 168).isActive = true
        let edges = NSSegmentedControl(labels: [L10n.text("左边缘"), L10n.text("右边缘")],
                                       trackingMode: .selectOne, target: nil, action: nil)
        edges.selectedSegment = original.preferredEdge == .left ? 0 : 1
        let colors = NSPopUpButton()
        colors.addItems(withTitles: [L10n.text("默认配色"), L10n.text("自定义色值")])
        if case .custom = original.colorToken { colors.selectItem(at: 1) }
        let hex = NSTextField(string: Self.hex(itemColor(original)))
        hex.placeholderString = "#RRGGBB"
        hex.widthAnchor.constraint(equalToConstant: 82).isActive = true
        hex.toolTip = L10n.text("选择自定义颜色后使用此色值")
        let allPresets = EdgeAIActionConfig.Preset.allCases
        let presets = NSPopUpButton()
        presets.addItems(withTitles: allPresets.map(\.localizedTitle))
        presets.selectItem(at: allPresets.firstIndex(of: original.aiAction?.preset ?? .summarize) ?? 0)
        let bounds = NSRect(x: 0, y: 0, width: 280, height: 80)
        let instructions = NSTextView(frame: bounds)
        instructions.string = original.aiAction?.customPrompt ?? ""
        instructions.isRichText = false
        instructions.font = .systemFont(ofSize: NSFont.systemFontSize)
        instructions.textContainer?.widthTracksTextView = true
        instructions.autoresizingMask = [.width]
        instructions.setAccessibilityLabel(L10n.text("补充指令"))
        let scroll = NSScrollView(frame: bounds)
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = instructions
        scroll.widthAnchor.constraint(equalToConstant: bounds.width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: bounds.height).isActive = true

        let scope = Self.scopeFields(for: original, currentApp: activeContextBundleID)
        let view = NSStackView(views: [Self.row(L10n.text("简称"), [label]), Self.row(L10n.text("边缘"), [edges]),
                                       Self.row(L10n.text("颜色"), [colors, hex]), Self.row(L10n.text("动作"), [presets]),
                                       Self.row(L10n.text("补充指令"), [scroll]), scope.view])
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 9
        view.edgeInsets = NSEdgeInsets(top: 12, left: 0, bottom: 5, right: 0)
        view.frame.size = view.fittingSize
        dialog.accessoryView = view
        dialog.window.initialFirstResponder = label

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn, MeetingPrivacyShield.allowsSensitivePresentation,
                  !self.isArranging, !NoteWindowManager.shared.isTrackingWindowGeometry,
                  NoteStore.shared.appearanceLibraryID() == original.libraryID else { return }
            let latest = self.item(for: original.identity)
            guard latest?.tabID == existing?.tabID else { return }
            let shortLabel = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard EdgeTabItem.isValidLabel(shortLabel) else {
                CaptureToast.shared.show(L10n.text("请输入 2–4 字简称或一个 Emoji"), accent: .systemOrange)
                return
            }
            guard allPresets.indices.contains(presets.indexOfSelectedItem),
                  let action = EdgeAIActionConfig(preset: allPresets[presets.indexOfSelectedItem],
                                                 customPrompt: instructions.string).normalized else {
                CaptureToast.shared.show(L10n.text("自定义动作需要指令，指令最多 16 KiB。"), accent: .systemOrange)
                return
            }
            var updated = latest ?? original
            updated.label = shortLabel
            updated.aiAction = action
            if colors.indexOfSelectedItem == 0 {
                updated.colorToken = .autoFromBackground
            } else if let color = Self.color(hex: hex.stringValue.trimmingCharacters(in: .whitespaces)) {
                updated.colorToken = .custom(Self.hex(color))
            } else {
                CaptureToast.shared.show(L10n.text("请输入 #RRGGBB 格式的颜色"), accent: .systemOrange)
                return
            }
            let edge: EdgeTabSide = edges.selectedSegment == 0 ? .left : .right
            if edge != updated.preferredEdge {
                updated.orderIndex = self.nextOrder(on: updated.displayKey, edge: edge)
                updated.preferredEdge = edge
            }
            if let ids = scope.selectedBindings { updated.boundAppBundleIDs = ids }
            self.updateItem(updated)
        }
        if let parent = anchor?.window, parent.canBecomeKey, parent.attachedSheet == nil {
            dialog.beginMeetingSensitiveSheet(for: parent, completion: finish)
        } else {
            withMenuTracking { finish(dialog.runMeetingSensitiveModal()) }
        }
    }

    @MainActor private struct ScopeFields {
        let view: NSView
        let popup: NSPopUpButton
        let currentApp: String?

        var selectedBindings: [String]? {
            switch popup.indexOfSelectedItem {
            case 1: return []
            case 2: return currentApp.map { [$0] }
            default: return nil
            }
        }
    }

    @MainActor private static func scopeFields(for tab: EdgeTabItem, currentApp: String?) -> ScopeFields {
        let names = tab.boundAppBundleIDs.map(applicationName(for:))
        let summary = NSTextField(wrappingLabelWithString: names.isEmpty ? L10n.text("全局显示") : names.joined(separator: " · "))
        summary.preferredMaxLayoutWidth = 270
        summary.widthAnchor.constraint(equalToConstant: 270).isActive = true
        let popup = NSPopUpButton()
        popup.menu?.autoenablesItems = false
        popup.addItems(withTitles: [L10n.text("保留当前显示范围"), L10n.text("全局显示")])
        if let currentApp {
            let name = applicationName(for: currentApp)
            popup.addItem(withTitle: L10n.text("绑定当前应用（\(name)）"))
        } else {
            popup.menu?.addItem(noExternalApplicationItem())
        }
        popup.selectItem(at: 0)
        let rows = NSStackView(views: [row(L10n.text("显示范围"), [summary]), popup])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 5
        return ScopeFields(view: rows, popup: popup, currentApp: currentApp)
    }

    private func removeConfiguredTab(_ identity: NoteAppearanceIdentity) {
        guard NoteStore.shared.resolveAppearanceIdentity(identity) != nil else { return }
        unset(identity)
    }

    private static func row(_ caption: String, _ fields: [NSView]) -> NSView {
        let label = NSTextField(labelWithString: caption)
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        let row = NSStackView(views: [label] + fields)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        return row
    }

    private func command(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let retained = MenuCommand(action)
        let item = NSMenuItem(title: title, action: #selector(MenuCommand.invoke), keyEquivalent: "")
        item.target = retained
        item.representedObject = retained
        return item
    }
}

extension EdgeEarPresentation {
    var localizedTitle: String {
        switch self {
        case .horizontalWave: return L10n.text("横向波浪")
        case .horizontalDrawer: return L10n.text("书签抽屉")
        case .horizontalGlass: return L10n.text("磨砂浮签")
        case .verticalSpine: return L10n.text("竖排书脊")
        }
    }
}
