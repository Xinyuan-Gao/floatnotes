import SwiftUI
import AppKit

extension Notification.Name {
    static let floatNotesResetBall = Notification.Name("floatNotesResetBall")
}

enum AIProviderPreset: String, CaseIterable {
    case custom, openAI, deepSeek, qwen, glm, kimi, openRouter, ollama

    var label: String {
        switch self {
        case .custom: return "自定义"
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .qwen: return "通义千问 (Qwen)"
        case .glm: return "智谱 GLM"
        case .kimi: return "Kimi (Moonshot)"
        case .openRouter: return "OpenRouter"
        case .ollama: return "本机 Ollama"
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
    @Published var noteBackground: String    { didSet { Settings.shared.noteBackground = noteBackground } }

    enum AITestState {
        case idle, testing, success(Int), failure(String)
    }

    @Published var aiEnabled: Bool {
        didSet {
            Settings.shared.aiEnabled = aiEnabled
            if aiEnabled { refreshAIKey() } else { resetAIConnectionTest() }
        }
    }
    @Published private(set) var aiPreset: AIProviderPreset
    @Published var aiBaseURL: String {
        didSet {
            Settings.shared.aiBaseURL = aiBaseURL
            markCustomAIPreset()
            refreshAIKey()
            resetAIConnectionTest()
        }
    }
    @Published var aiModelName: String {
        didSet {
            Settings.shared.aiModelName = aiModelName
            markCustomAIPreset()
            resetAIConnectionTest()
        }
    }
    @Published var aiVisionModelName: String {
        didSet { Settings.shared.aiVisionModelName = aiVisionModelName }
    }
    @Published var aiAPIKey = "" {
        didSet {
            guard !isLoadingAIKey, let aiKeyOrigin else { return }
            do {
                try AIKeychain.save(aiAPIKey, for: aiKeyOrigin)
                aiKeyError = nil
            } catch { aiKeyError = error.localizedDescription }
            resetAIConnectionTest()
        }
    }
    @Published private(set) var aiKeyOrigin: String?
    @Published private(set) var aiKeyError: String?
    @Published private(set) var aiTestState = AITestState.idle

    private var isApplyingAIPreset = false
    private var isLoadingAIKey = false
    private var aiTest: Task<Void, Never>?

    @Published var launchAtLoginNote: String = LaunchAtLogin.statusDescription
    @Published private(set) var notesDirectory = NoteStore.shared.root
    @Published private(set) var isChangingNotesDirectory = false

    init() {
        let s = Settings.shared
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
        noteBackground = s.noteBackground
        aiEnabled = s.aiEnabled
        aiPreset = AIProviderPreset(rawValue: s.aiProviderPreset) ?? .custom
        aiBaseURL = s.aiBaseURL
        aiModelName = s.aiModelName
        aiVisionModelName = s.aiVisionModelName
        if aiEnabled { refreshAIKey() }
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

    private func refreshAIKey() {
        let origin = AIClient.credentialOrigin(for: aiBaseURL)
        guard origin != aiKeyOrigin else { return }
        aiKeyOrigin = origin
        isLoadingAIKey = true
        defer { isLoadingAIKey = false }
        do {
            aiAPIKey = try origin.map { try AIKeychain.load(for: $0) } ?? ""
            aiKeyError = nil
        } catch {
            aiAPIKey = ""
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

    var body: some View {
        Form {
            storageLocationSection
            aiSection

            Section {
                Toggle("共享屏幕或录屏时隐藏悬浮窗", isOn: $model.hideInScreenShare)
                Text("尝试从共享画面隐藏悬浮笔记、钉图、悬浮球和提示。第三方会议或录屏软件可能仍会捕获这些窗口，请以共享预览为准。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("投屏隐私", systemImage: "eye.slash")
            }

            Section {
                Toggle("盖住菜单栏和程序坞", isOn: $model.coverMenuBar)
                Text(model.coverMenuBar
                     ? "笔记会浮在菜单栏和 Dock 之上，真正做到「谁也别想挡住我」。"
                     : "笔记浮在所有普通窗口之上，但会让开菜单栏和 Dock。推荐日常使用。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("置顶行为", systemImage: "pin.fill")
            }

            Section {
                Toggle("在程序坞中显示图标", isOn: $model.showInDock)
                Text(model.showInDock
                     ? "有 Dock 图标，也能用 ⌘Tab 切过来，更容易找到这个 App。"
                     : "纯菜单栏 App，不占 Dock、不进 ⌘Tab，更安静。")
                    .font(.caption).foregroundStyle(.secondary)

                Toggle("显示悬浮球", isOn: $model.showFloatingBall)
                Text("随时按 ⌥⌘B 隐藏 / 显示；也可以右键悬浮球，或从菜单栏里切。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("贴边位置", selection: $model.ballEdge) {
                    Text("屏幕右侧").tag("right")
                    Text("屏幕左侧").tag("left")
                }
                .pickerStyle(.segmented)
                .disabled(!model.showFloatingBall)
                Button("把悬浮球移回边缘") {
                    NotificationCenter.default.post(name: .floatNotesResetBall, object: nil)
                }
                .disabled(!model.showFloatingBall)
                Text("悬浮球可以拖到屏幕任意位置，靠近左右边缘时会自动吸附。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("启动按钮", systemImage: "circle.circle")
            }

            Section {
                Toggle("开机自动启动", isOn: $model.launchAtLogin)
                    .onChange(of: model.launchAtLogin) { _, _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            model.refreshLoginStatus()
                        }
                    }
                if !model.launchAtLoginNote.isEmpty {
                    Text(model.launchAtLoginNote)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("启动后", selection: $model.launchBehavior) {
                    Text("打开笔记目录").tag("library")
                    Text("恢复上次打开的笔记").tag("restore")
                }
                if model.launchBehavior == "restore" {
                    Toggle("启动时收起全部笔记", isOn: $model.collapseOnLaunch)
                    Text("恢复的笔记先收成细条，随时可以用 ⌥⌘R 展开。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("启动后在目录中选择要打开的笔记，上次的悬浮窗不会自动铺开。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Label("启动", systemImage: "power")
            }

            Section {
                HStack {
                    Text("默认正文字号")
                    Slider(value: $model.noteFontSize, in: TextStyleSlot.body.sizeRange, step: 1)
                    Text("\(Int(model.noteFontSize)) pt")
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                Picker("默认正文字体", selection: $model.noteFontFamily) {
                    ForEach(FontCatalog.all, id: \.key) { f in
                        Text(f.label).tag(f.key)
                    }
                }
                // 实时预览
                VStack(alignment: .leading, spacing: 4) {
                    Text("预览：读书笔记，笔记读书。")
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
                Label("编辑器 · 字体", systemImage: "textformat.size")
            }

            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 8)], spacing: 10) {
                    ForEach(BackgroundCatalog.all, id: \.key) { opt in
                        backgroundCell(opt, selected: model.noteBackground == opt.key) {
                            model.noteBackground = opt.key
                        }
                    }
                }
                .padding(.vertical, 4)
                Text("所有笔记的默认背景。想给某一篇单独设，用菜单栏里的「当前笔记 › 背景」。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("选了背景之后主题会跟着背景走（浅底配深字、深底配浅字），否则会看不清。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("笔记背景", systemImage: "photo.on.rectangle.angled")
            }

            Section {
                Picker("划词后", selection: $model.captureMode) {
                    Text("静默存入今日笔记").tag("daily")
                    Text("弹出新窗口").tag("window")
                }
                .pickerStyle(.radioGroup)
                Text(model.captureMode == "daily"
                     ? "在原文选中文字后按 ⌥⌘E，摘录会存入今日笔记并显示提示。按 ⌥⌘T 查看，按 ⌥⌘G 整理归档。"
                     : "在原文选中文字后按 ⌥⌘E，每条摘录会新建一篇笔记并打开独立窗口。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("划词捕获", systemImage: "scissors")
            }

            Section {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    shortcutRow("⌥⌘E", "划词捕获（存入今日笔记 / 弹窗）")
                    if model.aiEnabled { shortcutRow("⌥⌘I", "划词问 AI") }
                    shortcutRow("⌥⌘T", "打开今日笔记")
                    shortcutRow("⌥⌘N", "新建笔记")
                    shortcutRow("⌥⌘H", "显示 / 隐藏全部笔记")
                    shortcutRow("⌥⌘R", "全部收起 / 展开")
                    shortcutRow("⌥⌘L", "切换置顶层级")
                }
            } header: {
                Label("快捷键", systemImage: "keyboard")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 860)
        .onAppear { model.refreshLoginStatus() }
        .onReceive(NotificationCenter.default.publisher(for: Settings.didChange)) { _ in
            model.refreshDefaultTypography()
            model.refreshNotesDirectory()
            model.refreshAIEnabled()
            if model.hideInScreenShare != Settings.shared.hideInScreenShare {
                model.hideInScreenShare = Settings.shared.hideInScreenShare
            }
        }
    }

    private var aiSection: some View {
        Section {
            Toggle("开启 AI 功能", isOn: $model.aiEnabled)
            if model.aiEnabled {
                Picker("服务商预设", selection: Binding(get: { model.aiPreset }, set: model.applyAIPreset)) {
                    ForEach(AIProviderPreset.allCases, id: \.self) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                TextField("接口地址", text: $model.aiBaseURL, prompt: Text("https://api.openai.com/v1"))
                    .accessibilityIdentifier("AIBaseURL")
                LabeledContent("API Key") {
                    HStack(spacing: 6) {
                        Group {
                            if showAPIKey {
                                TextField("API Key", text: $model.aiAPIKey, prompt: Text("本机 Ollama 可留空"))
                            } else {
                                SecureField("API Key", text: $model.aiAPIKey, prompt: Text("本机 Ollama 可留空"))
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
                        .accessibilityLabel(showAPIKey ? "隐藏 API Key" : "显示 API Key")
                        .help(showAPIKey ? "隐藏 API Key" : "显示 API Key")
                    }
                    .disabled(model.aiKeyOrigin == nil)
                }
                if let error = model.aiKeyError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.red)
                }
                TextField("模型名称", text: $model.aiModelName, prompt: Text("gpt-4o-mini"))
                    .accessibilityIdentifier("AIModelName")
                TextField("识图模型（可选）", text: $model.aiVisionModelName, prompt: Text("留空时复用上方模型"))
                    .accessibilityIdentifier("AIVisionModelName")
                HStack(spacing: 8) {
                    Button("测试连接") { model.testAIConnection() }
                        .accessibilityIdentifier("AITestConnection")
                        .disabled(isTestingAIConnection)
                    aiTestStatus
                }
            } else {
                Text("开启后可在钉图、划词、笔记编辑和今日整理中使用 AI 助手")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Label("AI 助手", systemImage: "sparkles")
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
            Text("测试中…").foregroundStyle(.secondary)
        case .success(let duration):
            Label("连接成功（\(duration)ms）", systemImage: "checkmark")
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
                Button("更改位置…") { SettingsWindowController.shared.chooseNotesDirectory() }
                Button("恢复默认位置") { SettingsWindowController.shared.switchNotesDirectory(to: nil) }
                    .disabled(model.notesDirectory == NoteStore.defaultRoot)
            }
            .disabled(model.isChangingNotesDirectory)
            HStack {
                Button("打开笔记文件夹") { NSWorkspace.shared.open(NoteStore.shared.root) }
                Button("打开附件文件夹") { NSWorkspace.shared.open(NoteStore.shared.attachmentsDir) }
            }
            Text("可将目录选到 iCloud Drive 实现多端同步，或指向 Obsidian 库文件夹直接共库编辑。")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Label("存储位置", systemImage: "folder")
        }
    }

    @ViewBuilder
    private func backgroundCell(_ opt: BackgroundOption, selected: Bool,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.10))
                    if let img = BackgroundCatalog.thumbnail(for: opt.key) {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else {
                        Image(systemName: "nosign").font(.system(size: 18))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 62, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.22),
                                lineWidth: selected ? 2.5 : 1)
                )
                Text(opt.label)
                    .font(.system(size: 9))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .lineLimit(1).frame(width: 66)
            }
        }
        .buttonStyle(.plain)
        .help(opt.label)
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

    func chooseNotesDirectory() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择笔记存储位置"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = NoteStore.shared.root
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let target = panel.url else { return }
            self?.switchNotesDirectory(to: target)
        }
    }

    func switchNotesDirectory(to url: URL?) {
        model.switchNotesDirectory(to: url) { [weak self] result in
            guard case .failure(let error) = result, let window = self?.window else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法更改笔记存储位置"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好")
            alert.beginSheetModal(for: window)
        }
    }

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(model: model))
        let w = NSWindow(contentViewController: hosting)
        w.title = "悬浮笔记 · 设置"
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.isReleasedWhenClosed = false
        w.center()
        w.level = .normal
        window = w

        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
