import SwiftUI
import AppKit

extension Notification.Name {
    static let floatNotesResetBall = Notification.Name("floatNotesResetBall")
}

enum AIProviderPreset: String, CaseIterable {
    case custom, openAI, deepSeek, qwen, glm, kimi, openRouter, ollama

    var label: String {
        switch self {
        case .custom: return L10n.text("自定义")
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .qwen: return L10n.text("通义千问 (Qwen)")
        case .glm: return L10n.text("智谱 GLM")
        case .kimi: return "Kimi (Moonshot)"
        case .openRouter: return "OpenRouter"
        case .ollama: return L10n.text("本机 Ollama")
        }
    }

    var defaults: (url: String, model: String)? {
        switch self {
        case .custom: return nil
        case .openAI: return ("https://api.openai.com/v1", "gpt-4o-mini")
        case .deepSeek: return ("https://api.deepseek.com", "deepseek-flash")
        case .qwen: return ("https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus")
        case .glm: return ("https://open.bigmodel.cn/api/paas/v4", "glm-5.3-flash")
        case .kimi: return ("https://api.moonshot.cn/v1", "kimi-k3.1-pro")
        case .openRouter: return ("https://openrouter.ai/api/v1", "openai/gpt-4o-mini")
        case .ollama: return ("http://localhost:11434/v1", "llama3.2")
        }
    }
}

/// 设置项的 SwiftUI 模型：读写都落到 Settings（UserDefaults）
final class SettingsModel: ObservableObject {
    @Published var appLanguage: AppLanguage { didSet { Settings.shared.appLanguage = appLanguage } }
    @Published var coverMenuBar: Bool        { didSet { Settings.shared.coverMenuBar = coverMenuBar } }
    @Published var hideInScreenShare: Bool   { didSet { Settings.shared.hideInScreenShare = hideInScreenShare } }
    @Published var showFloatingBall: Bool    { didSet { Settings.shared.showFloatingBall = showFloatingBall } }
    @Published var ballEdge: String          { didSet { Settings.shared.ballEdge = ballEdge } }
    @Published var launchBehavior: String   { didSet { Settings.shared.launchBehavior = launchBehavior } }
    @Published var collapseOnLaunch: Bool    { didSet { Settings.shared.collapseOnLaunch = collapseOnLaunch } }
    @Published var launchAtLogin: Bool       { didSet { Settings.shared.launchAtLogin = launchAtLogin } }
    @Published var noteFontSize: Double {
        didSet {
            if Settings.shared.noteFontSize != noteFontSize { Settings.shared.noteFontSize = noteFontSize }
        }
    }
    @Published var noteFontFamily: String {
        didSet {
            if Settings.shared.noteFontFamily != noteFontFamily { Settings.shared.noteFontFamily = noteFontFamily }
        }
    }
    @Published var captureMode: String       { didSet { Settings.shared.captureMode = captureMode } }
    @Published var showInDock: Bool          { didSet { Settings.shared.showInDock = showInDock } }

    enum AITestState {
        case idle, testing, success(Int), failure(String)
    }

    @Published var aiEnabled: Bool {
        didSet {
            Settings.shared.aiEnabled = aiEnabled
            if aiEnabled { loadAIKeyIfNeeded() } else { resetAIConnectionTest() }
        }
    }
    @Published private(set) var aiPreset: AIProviderPreset
    @Published var aiBaseURL: String {
        didSet {
            Settings.shared.aiBaseURL = aiBaseURL
            aiVisionImageLimit = Settings.shared.aiVisionImageLimit
            markCustomAIPreset()
            resetAIConnectionTest()
        }
    }
    @Published var aiModelName: String {
        didSet {
            Settings.shared.aiModelName = aiModelName
            aiVisionImageLimit = Settings.shared.aiVisionImageLimit
            markCustomAIPreset()
            resetAIConnectionTest()
        }
    }
    @Published var aiVisionModelName: String {
        didSet {
            Settings.shared.aiVisionModelName = aiVisionModelName
            aiVisionImageLimit = Settings.shared.aiVisionImageLimit
        }
    }
    @Published private(set) var aiVisionImageLimit: Int
    @Published var aiAPIKey = "" {
        didSet {
            guard !isLoadingAIKey else { return }
            hasLoadedAIKey = true
            do {
                try AIKeychain.save(aiAPIKey)
                aiKeyError = nil
            } catch { aiKeyError = error.localizedDescription }
            resetAIConnectionTest()
        }
    }
    @Published private(set) var aiKeyError: String?
    @Published private(set) var aiTestState = AITestState.idle

    private var isApplyingAIPreset = false
    private var isLoadingAIKey = false
    private var hasLoadedAIKey = false
    private var aiTest: Task<Void, Never>?

    @Published var launchAtLoginNote: String = LaunchAtLogin.statusDescription
    @Published private(set) var notesDirectory = NoteStore.shared.root
    @Published private(set) var isChangingNotesDirectory = false

    init() {
        let s = Settings.shared
        appLanguage = s.appLanguage
        coverMenuBar = s.coverMenuBar
        hideInScreenShare = s.hideInScreenShare
        showFloatingBall = s.showFloatingBall
        ballEdge = s.ballEdge
        launchBehavior = s.launchBehavior
        collapseOnLaunch = s.collapseOnLaunch
        launchAtLogin = s.launchAtLogin
        noteFontSize = s.noteFontSize
        noteFontFamily = s.noteFontFamily
        captureMode = s.captureMode
        showInDock = s.showInDock
        aiEnabled = s.aiEnabled
        aiPreset = AIProviderPreset(rawValue: s.aiProviderPreset) ?? .custom
        aiBaseURL = s.aiBaseURL
        aiModelName = s.aiModelName
        aiVisionModelName = s.aiVisionModelName
        aiVisionImageLimit = s.aiVisionImageLimit
        if aiEnabled { loadAIKeyIfNeeded() }
    }

    func setAIImageLimit(_ number: Int) {
        Settings.shared.aiVisionImageLimit = number
        aiVisionImageLimit = Settings.shared.aiVisionImageLimit
    }

    func applyAIPreset(_ selected: AIProviderPreset) {
        aiPreset = selected
        Settings.shared.aiProviderPreset = selected.rawValue
        guard let values = selected.defaults else { return }
        isApplyingAIPreset = true
        aiBaseURL = values.url
        aiModelName = values.model
        isApplyingAIPreset = false
    }

    private func markCustomAIPreset() {
        guard !isApplyingAIPreset, aiPreset != .custom else { return }
        applyAIPreset(.custom)
    }

    private func loadAIKeyIfNeeded() {
        guard !hasLoadedAIKey else { return }
        isLoadingAIKey = true
        defer { isLoadingAIKey = false }
        do {
            let legacyOrigin = AIClient.credentialOrigin(for: aiBaseURL)
            aiAPIKey = try AIKeychain.load(legacyOrigin: legacyOrigin)
            hasLoadedAIKey = true
            aiKeyError = nil
        } catch {
            aiKeyError = error.localizedDescription
        }
    }

    private func resetAIConnectionTest() {
        aiTest?.cancel()
        aiTest = nil
        aiTestState = .idle
    }

    func refreshAIEnabled() {
        let enabled = Settings.shared.aiEnabled
        if enabled != aiEnabled { aiEnabled = enabled }
    }

    @MainActor func testAIConnection() {
        resetAIConnectionTest()
        guard aiKeyError == nil else {
            aiTestState = .failure(aiKeyError ?? "")
            return
        }
        aiTestState = .testing
        aiTest = Task { [weak self] in
            do {
                let duration = try await AIClient.testConnection()
                guard !Task.isCancelled else { return }
                self?.aiTestState = .success(duration)
            } catch {
                guard !Task.isCancelled else { return }
                self?.aiTestState = .failure(error.localizedDescription)
            }
        }
    }

    func refreshLoginStatus() {
        launchAtLoginNote = LaunchAtLogin.statusDescription
        launchAtLogin = Settings.shared.launchAtLogin
    }

    func refreshDefaultTypography() {
        let settings = Settings.shared
        if noteFontSize != settings.noteFontSize { noteFontSize = settings.noteFontSize }
        if noteFontFamily != settings.noteFontFamily { noteFontFamily = settings.noteFontFamily }
    }

    func refreshNotesDirectory() {
        let directory = NoteStore.shared.root
        if notesDirectory != directory { notesDirectory = directory }
    }

    func switchNotesDirectory(to url: URL?, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        isChangingNotesDirectory = true
        delegate.changeNotesDirectory(to: url) { result in
            self.refreshNotesDirectory()
            self.isChangingNotesDirectory = false
            completion(result)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var showAPIKey = false
    @State private var ballShortcut = FloatingBallShortcut.preference

    var body: some View {
        Form {
            generalSection
            storageLocationSection
            aiSection

            Section {
                Toggle(L10n.text("悬页截图中过滤自身浮窗"), isOn: $model.hideInScreenShare)
                Text(L10n.text("设置本地窗口属性，供悬页自己的截图过滤使用。第三方会议应用决定共享范围，会议提词需在独立接收端核验。"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(L10n.text("悬页截图"), systemImage: "eye.slash")
            }

            Section {
                Toggle(L10n.text("盖住菜单栏和程序坞"), isOn: $model.coverMenuBar)
                Text(model.coverMenuBar
                     ? L10n.text("笔记会浮在菜单栏和 Dock 之上，真正做到「谁也别想挡住我」。")
                     : L10n.text("笔记浮在所有普通窗口之上，但会让开菜单栏和 Dock。推荐日常使用。"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(L10n.text("置顶行为"), systemImage: "pin.fill")
            }

            Section {
                Toggle(L10n.text("在程序坞中显示图标"), isOn: $model.showInDock)
                Text(model.showInDock
                     ? L10n.text("有 Dock 图标，也能用 ⌘Tab 切过来，更容易找到这个 App。")
                     : L10n.text("纯菜单栏 App，不占 Dock、不进 ⌘Tab，更安静。"))
                    .font(.caption).foregroundStyle(.secondary)

                Toggle(L10n.text("显示悬页入口"), isOn: $model.showFloatingBall)
                Text(L10n.text("悬页有焦点时按 ⌥⌘B 切换。菜单栏也有同一操作。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(L10n.text("悬浮球全局快捷键"))
                    Spacer()
                    FloatingBallShortcutRecorder(value: $ballShortcut)
                        .frame(minWidth: 144, idealWidth: 160, maxWidth: 180)
                    if ballShortcut != nil {
                        Button(L10n.text("清除")) { ballShortcut = nil }
                    }
                }
                Text(L10n.text("默认未设置。录入时按下一个带修饰键的字母或数字。"))
                    .font(.caption).foregroundStyle(.secondary)
                Picker(L10n.text("贴边位置"), selection: $model.ballEdge) {
                    Text(L10n.text("屏幕右侧")).tag("right")
                    Text(L10n.text("屏幕左侧")).tag("left")
                }
                .pickerStyle(.segmented)
                .disabled(!model.showFloatingBall)
                Button(L10n.text("把悬浮球移回边缘")) {
                    NotificationCenter.default.post(name: .floatNotesResetBall, object: nil)
                }
                .disabled(!model.showFloatingBall)
                Text(L10n.text("整合模式可在菜单栏的「侧边索引标签」中设置。独立悬浮球可拖动，靠近左右边缘时会自动吸附。"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(L10n.text("启动按钮"), systemImage: "circle.circle")
            }

            Section {
                Toggle(L10n.text("开机自动启动"), isOn: $model.launchAtLogin)
                    .onChange(of: model.launchAtLogin) { _, _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            model.refreshLoginStatus()
                        }
                    }
                if !model.launchAtLoginNote.isEmpty {
                    Text(model.launchAtLoginNote)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker(L10n.text("启动后"), selection: $model.launchBehavior) {
                    Text(L10n.text("打开笔记目录")).tag("library")
                    Text(L10n.text("恢复上次打开的笔记")).tag("restore")
                }
                if model.launchBehavior == "restore" {
                    Toggle(L10n.text("启动时收起全部笔记"), isOn: $model.collapseOnLaunch)
                    Text(L10n.text("恢复的笔记先收成细条，随时可以用 ⌥⌘R 展开。"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(L10n.text("启动后在目录中选择要打开的笔记，上次的悬浮窗不会自动铺开。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Label(L10n.text("启动"), systemImage: "power")
            }

            Section {
                HStack {
                    Text(L10n.text("默认正文字号"))
                    Slider(value: $model.noteFontSize, in: TextStyleSlot.body.sizeRange, step: 1)
                    Text("\(Int(model.noteFontSize)) pt")
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                Picker(L10n.text("默认正文字体"), selection: $model.noteFontFamily) {
                    ForEach(FontCatalog.all, id: \.key) { f in
                        Text(f.label).tag(f.key)
                    }
                }
                // 实时预览
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("预览：读书笔记，笔记读书。"))
                        .font(.custom(FontCatalog.previewFont(for: model.noteFontFamily)
                                      ?? ".AppleSystemUIFont",
                                      size: model.noteFontSize))
                    Text("The quick brown fox · 0123456789")
                        .font(.custom(FontCatalog.previewFont(for: model.noteFontFamily)
                                      ?? ".AppleSystemUIFont",
                                      size: max(11, model.noteFontSize - 3)))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Label(L10n.text("编辑器 · 字体"), systemImage: "textformat.size")
            }

            Section {
                Button(L10n.text("设置默认外观…")) { SettingsWindowController.shared.showAppearanceDefaults() }
                Text(L10n.text("只更新继承对应字段的笔记。单篇调整从该笔记的「⋯」打开。"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(L10n.text("默认外观"), systemImage: "photo.on.rectangle.angled")
            }

            Section {
                SettingsEdgeAppearancePicker()
                    .frame(maxWidth: .infinity)
                    .frame(height: EdgeAppearancePicker.preferredHeight)
            } header: {
                Label(L10n.text("侧边索引标签"), systemImage: "sidebar.right")
            }

            Section {
                Picker(L10n.text("划词后"), selection: $model.captureMode) {
                    Text(L10n.text("静默存入今日笔记")).tag("daily")
                    Text(L10n.text("弹出新窗口")).tag("window")
                }
                .pickerStyle(.radioGroup)
                Text(model.captureMode == "daily"
                     ? L10n.text("在原文选中文字后按 ⌥⌘E，摘录会存入今日笔记并显示提示。按 ⌥⌘T 查看，按 ⌥⌘G 整理归档。")
                     : L10n.text("在原文选中文字后按 ⌥⌘E，每条摘录会新建一篇笔记并打开独立窗口。"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(L10n.text("划词捕获"), systemImage: "scissors")
            }

            Section {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    shortcutRow("⌥⌘E", L10n.text("划词捕获（存入今日笔记 / 弹窗）"))
                    if model.aiEnabled { shortcutRow("⌥⌘I", L10n.text("划词问 AI")) }
                    shortcutRow("⌥⌘T", L10n.text("打开今日笔记"))
                    shortcutRow("⌥⌘N", L10n.text("新建笔记"))
                    shortcutRow("⌥⌘H", L10n.text("显示 / 隐藏全部笔记"))
                    shortcutRow("⌥⌘R", L10n.text("全部收起 / 展开"))
                    shortcutRow("⌥⌘L", L10n.text("切换置顶层级"))
                }
            } header: {
                Label(L10n.text("快捷键"), systemImage: "keyboard")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 860)
        .onAppear {
            model.refreshLoginStatus()
        }
        .onChange(of: ballShortcut) { _, choice in FloatingBallShortcut.preference = choice }
        .onReceive(NotificationCenter.default.publisher(for: Settings.didChange)) { _ in
            model.refreshDefaultTypography()
            model.refreshNotesDirectory()
            model.refreshAIEnabled()
            if model.hideInScreenShare != Settings.shared.hideInScreenShare {
                model.hideInScreenShare = Settings.shared.hideInScreenShare
            }
        }
    }

    private var generalSection: some View {
        Section {
            Picker(L10n.text("界面语言 / Language"), selection: $model.appLanguage) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    Text(language.label).tag(language)
                }
            }
            if model.appLanguage != L10n.launchPreference {
                Text(L10n.text("重启悬页后，全部窗口、编辑器及系统右键菜单会使用所选语言。"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.text("立即重启生效")) {
                    (NSApp.delegate as? AppDelegate)?.restartForLanguageChange()
                }
            }
        } header: {
            Label(L10n.text("通用"), systemImage: "gearshape")
        }
    }

    private var aiSection: some View {
        Section {
            Toggle(L10n.text("开启 AI 功能"), isOn: $model.aiEnabled)
            if model.aiEnabled {
                Picker(L10n.text("服务商预设"), selection: Binding(get: { model.aiPreset }, set: model.applyAIPreset)) {
                    ForEach(AIProviderPreset.allCases, id: \.self) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                TextField(L10n.text("接口地址"), text: $model.aiBaseURL, prompt: Text("https://api.openai.com/v1"))
                    .accessibilityIdentifier("AIBaseURL")
                LabeledContent(L10n.text("API Key")) {
                    HStack(spacing: 6) {
                        Group {
                            if showAPIKey {
                                TextField(L10n.text("API Key"), text: $model.aiAPIKey, prompt: Text(L10n.text("本机 Ollama 可留空")))
                            } else {
                                SecureField(L10n.text("API Key"), text: $model.aiAPIKey, prompt: Text(L10n.text("本机 Ollama 可留空")))
                            }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("AIAPIKey")
                        Button {
                            showAPIKey.toggle()
                        } label: {
                            Image(systemName: showAPIKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showAPIKey ? L10n.text("隐藏 API Key") : L10n.text("显示 API Key"))
                        .help(showAPIKey ? L10n.text("隐藏 API Key") : L10n.text("显示 API Key"))
                    }
                }
                if let error = model.aiKeyError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.red)
                }
                TextField(L10n.text("模型名称"), text: $model.aiModelName, prompt: Text("gpt-4o-mini"))
                    .accessibilityIdentifier("AIModelName")
                TextField(L10n.text("识图模型（可选）"), text: $model.aiVisionModelName, prompt: Text(L10n.text("留空时复用上方模型")))
                    .accessibilityIdentifier("AIVisionModelName")
                Picker(L10n.text("当前识图模型的图片上限"), selection: Binding(
                    get: { model.aiVisionImageLimit }, set: model.setAIImageLimit
                )) {
                    Text(L10n.text("未确认或不支持")).tag(0)
                    ForEach(1...AIClient.RequestLimits.maxImages, id: \.self) { count in
                        Text(L10n.text("\(count) 张")).tag(count)
                    }
                }
                .accessibilityIdentifier("AIVisionImageLimit")
                Text(L10n.text("按服务商公布的当前识图模型能力设置。未确认时仅可选本地 OCR 文本。"))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(L10n.text("测试连接")) { model.testAIConnection() }
                        .accessibilityIdentifier("AITestConnection")
                        .disabled(isTestingAIConnection)
                    aiTestStatus
                }
                Text(L10n.text("测试连接只向当前接口发送固定问题 “Reply with OK.”。"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.text("开启后可在钉图、划词、笔记编辑和今日整理中使用 AI 助手"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Label(L10n.text("AI 助手"), systemImage: "sparkles")
        }
        .animation(.easeInOut(duration: 0.22), value: model.aiEnabled)
        .onChange(of: model.aiEnabled) { _, enabled in if !enabled { showAPIKey = false } }
        .onDisappear { showAPIKey = false }
    }

    private var isTestingAIConnection: Bool {
        if case .testing = model.aiTestState { return true }
        return false
    }

    @ViewBuilder private var aiTestStatus: some View {
        switch model.aiTestState {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .controlSize(.small)
            Text(L10n.text("测试中…")).foregroundStyle(.secondary)
        case .success(let duration):
            Label(L10n.text("连接成功（\(duration)ms）"), systemImage: "checkmark")
                .foregroundStyle(.green)
        case .failure(let error):
            Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }
    }

    private var storageLocationSection: some View {
        Section {
            Text(model.notesDirectory.path)
                .font(.callout)
                .textSelection(.enabled)
            HStack {
                Button(L10n.text("更改位置…")) { SettingsWindowController.shared.chooseNotesDirectory() }
                Button(L10n.text("恢复默认位置")) { SettingsWindowController.shared.switchNotesDirectory(to: nil) }
                    .disabled(model.notesDirectory == NoteStore.defaultRoot)
            }
            .disabled(model.isChangingNotesDirectory)
            HStack {
                Button(L10n.text("打开笔记文件夹")) { NSWorkspace.shared.open(NoteStore.shared.root) }
                Button(L10n.text("打开附件文件夹")) { NSWorkspace.shared.open(NoteStore.shared.attachmentsDir) }
            }
            Text(L10n.text("可将目录选到 iCloud Drive 实现多端同步，或指向 Obsidian 库文件夹直接共库编辑。"))
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Label(L10n.text("存储位置"), systemImage: "folder")
        }
    }

    private func shortcutRow(_ key: String, _ desc: String) -> some View {
        GridRow {
            Text(key)
                .font(.system(.body, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            Text(desc).foregroundStyle(.secondary)
        }
    }
}

/// 设置窗口控制器
final class SettingsWindowController {

    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let model = SettingsModel()

    private var edgeAppearanceWindow: NSWindow?

    @MainActor func showEdgeAppearance() {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        if edgeAppearanceWindow == nil {
            let picker = EdgeTabs.shared.makeAppearancePicker()
            let size = picker.intrinsicContentSize
            let bounds = NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 32)
            let panel = MeetingSensitiveWindow(contentRect: bounds, styleMask: [.titled, .closable],
                                               backing: .buffered, defer: false)
            panel.title = L10n.text("边签外观（全局）")
            panel.isReleasedWhenClosed = false
            picker.frame = bounds.insetBy(dx: 20, dy: 16)
            panel.contentView?.addSubview(picker)
            panel.center()
            edgeAppearanceWindow = panel
        }
        edgeAppearanceWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showAppearanceDefaults() {
        guard let anchor = window?.contentView else { return }
        let point = NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        NoteActionRouter.shared.showAppearanceDefaults(anchor: anchor,
            rect: NSRect(origin: point, size: NSSize(width: 1, height: 1)))
    }

    func chooseNotesDirectory() {
        guard let generation = MeetingPrivacyShield.presentationGeneration, let window else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("选择笔记存储位置")
        panel.prompt = L10n.text("选择")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = NoteStore.shared.root
        panel.beginSheetModal(for: window) { [weak self] response in
            guard MeetingPrivacyShield.presentationGeneration == generation,
                  response == .OK, let target = panel.url else { return }
            self?.switchNotesDirectory(to: target)
        }
    }

    func switchNotesDirectory(to url: URL?) {
        model.switchNotesDirectory(to: url) { [weak self] result in
            guard case .failure(let error) = result, let window = self?.window else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.text("无法更改笔记存储位置")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L10n.text("好"))
            alert.beginMeetingSensitiveSheet(for: window)
        }
    }

    func show() {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(model: model))
        let w = MeetingSensitiveWindow(contentViewController: hosting)
        w.title = L10n.text("悬页 · 设置")
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.isReleasedWhenClosed = false
        w.center()
        w.level = .normal
        window = w

        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct SettingsEdgeAppearancePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> EdgeAppearancePicker { EdgeTabs.shared.makeAppearancePicker() }
    func updateNSView(_ picker: EdgeAppearancePicker, context: Context) {}
}

private struct FloatingBallShortcutRecorder: NSViewRepresentable {
    @Binding var value: FloatingBallShortcut?

    func makeNSView(context: Context) -> FloatingBallShortcutField {
        FloatingBallShortcutField()
    }

    func updateNSView(_ field: FloatingBallShortcutField, context: Context) {
        field.configure(value) { value = $0 }
    }
}

final class FloatingBallShortcutField: NSButton {
    private var selected: FloatingBallShortcut?
    private var onChange: ((FloatingBallShortcut) -> Void)?
    private(set) var isRecording = false

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(beginRecording)
        setAccessibilityLabel(L10n.text("录入悬浮球全局快捷键"))
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    func configure(_ value: FloatingBallShortcut?, onChange: @escaping (FloatingBallShortcut) -> Void) {
        selected = value
        self.onChange = onChange
        if !isRecording { showSelection() }
    }

    @objc private func beginRecording() {
        guard window?.makeFirstResponder(self) == true else { return }
        isRecording = true
        title = L10n.text("按下快捷键…")
    }

    override func resignFirstResponder() -> Bool {
        showSelection()
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }
        if event.keyCode == 53 {
            showSelection()
        } else if let shortcut = FloatingBallShortcut(event: event) {
            selected = shortcut
            onChange?(shortcut)
            showSelection()
        } else {
            title = FloatingBallShortcut.isLocalToggle(event) ? L10n.text("⌥⌘B 仅用于应用内") : L10n.text("请选择带修饰键的组合")
        }
    }

    private func showSelection() {
        isRecording = false
        title = selected.map { L10n.text("\($0.label) · 更改") } ?? L10n.text("录入快捷键…")
    }
}
