import AppKit
import CryptoKit
import ServiceManagement

enum TextStyleSlot: String, CaseIterable {
    case body, h1, h2, h3, quote

    var sizeRange: ClosedRange<Double> {
        switch self {
        case .body, .quote: return 12...28
        case .h1: return 16...48
        case .h2: return 14...40
        case .h3: return 13...32
        }
    }

    var sizeScale: Double {
        switch self {
        case .body, .quote: return 1
        case .h1: return 1.625
        case .h2: return 1.3125
        case .h3: return 1.125
        }
    }

    var defaultBold: Bool { self == .h1 || self == .h2 || self == .h3 }

    func boundedSize(_ size: Double) -> Double { min(max(size, sizeRange.lowerBound), sizeRange.upperBound) }

    func defaultSize(from baseSize: Double) -> Double {
        boundedSize(sizeScale == 1 ? baseSize : (baseSize * sizeScale).rounded())
    }
}

struct TextStyleOverride: Codable, Equatable {
    var family: String?
    var size: Double?
    var bold: Bool?
    var italic: Bool?
    var color: String?

    private static let families = Set(FontCatalog.all.map(\.key))
    private static let colors: Set<String> = ["default", "red", "orange", "yellow", "green", "blue",
                                              "purple", "pink", "gray"]

    static func validFamily(_ family: String?) -> String? {
        family.flatMap { families.contains($0) ? $0 : nil }
    }

    var isEmpty: Bool { self == TextStyleOverride() }

    mutating func apply(_ change: TextStyleOverride, slot: TextStyleSlot) {
        if change.family == "global" {
            family = nil
        } else if let family = Self.validFamily(change.family) {
            self.family = family
        }
        if let size = change.size, size.isFinite { self.size = slot.boundedSize(size) }
        if let bold = change.bold { self.bold = bold }
        if let italic = change.italic { self.italic = italic }
        if let color = change.color, Self.colors.contains(color) { self.color = color }
    }
}

struct ResolvedTextStyle: Encodable {
    let family: String
    let cssFamily: String
    let size: Double
    let bold: Bool
    let italic: Bool
    let color: String
    let inheritsFamily: Bool
    let inheritsSize: Bool
    let own: Bool
    let minSize: Double
    let maxSize: Double
}

/// 全局设置。用 UserDefaults 持久化，变更时发通知让各窗口实时响应。
final class Settings {

    static let shared = Settings()
    static let didChange = Notification.Name("FloatNotesSettingsDidChange")
    static let noteAppearanceDefaultsDidChange = Notification.Name("FloatNotesAppearanceDefaultsDidChange")

    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "aiEnabled": false,
            "coverMenuBar": false,
            "hideInScreenShare": false,
            "showFloatingBall": true,
            "ballEdge": "right",
            "launchAtLogin": false,
            "launchBehavior": "library",
            "collapseOnLaunch": true,
            "noteFontSize": 16.0,
            "noteFontFamily": "system",
            "captureMode": "daily",
            "showInDock": true
        ])
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    var appLanguage: AppLanguage {
        get { AppLanguage.preference(in: d) }
        set {
            // Snapshot the running language before staging new preferences.
            _ = L10n.launchPreference
            newValue.save(in: d)
        }
    }

    // MARK: - AI 助手

    var aiEnabled: Bool {
        get { d.bool(forKey: "aiEnabled") }
        set {
            guard newValue != aiEnabled else { return }
            d.set(newValue, forKey: "aiEnabled")
            AIClient.didChangeConfiguration()
            notify()
        }
    }

    var aiBaseURL: String {
        get { d.string(forKey: "aiBaseURL") ?? "" }
        set {
            guard newValue != aiBaseURL else { return }
            d.set(newValue, forKey: "aiBaseURL")
            AIClient.didChangeConfiguration()
        }
    }

    var aiModelName: String {
        get { d.string(forKey: "aiModelName") ?? "" }
        set {
            guard newValue != aiModelName else { return }
            d.set(newValue, forKey: "aiModelName")
            AIClient.didChangeConfiguration()
        }
    }

    var aiVisionModelName: String {
        get { d.string(forKey: "aiVisionModelName") ?? "" }
        set {
            guard newValue != aiVisionModelName else { return }
            d.set(newValue, forKey: "aiVisionModelName")
            AIClient.didChangeConfiguration()
        }
    }

    // A declaration belongs to this exact destination and effective image model.
    // Unknown and unsupported capabilities both fail closed until configured.
    private var aiVisionCapabilityScope: Data? {
        let base = aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = aiVisionModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = explicit.isEmpty ? aiModelName.trimmingCharacters(in: .whitespacesAndNewlines) : explicit
        guard !base.isEmpty, !model.isEmpty, let input = try? JSONEncoder().encode([base, model]) else { return nil }
        return Data(SHA256.hash(data: input))
    }

    var aiVisionImageLimit: Int {
        get {
            guard let scope = aiVisionCapabilityScope,
                  let saved = d.dictionary(forKey: "aiVisionCapability"),
                  saved["scope"] as? Data == scope,
                  let limit = saved["limit"] as? Int,
                  (0...AIClient.RequestLimits.maxImages).contains(limit) else { return 0 }
            return limit
        }
        set {
            guard let scope = aiVisionCapabilityScope else { return }
            let limit = min(max(newValue, 0), AIClient.RequestLimits.maxImages)
            guard limit != aiVisionImageLimit else { return }
            d.set(["scope": scope, "limit": limit], forKey: "aiVisionCapability")
            AIClient.didChangeConfiguration()
        }
    }

    var aiProviderPreset: String {
        get { d.string(forKey: "aiProviderPreset") ?? "custom" }
        set { d.set(newValue, forKey: "aiProviderPreset") }
    }

    // MARK: - 置顶层级

    /// 是否让笔记盖住菜单栏和 Dock。
    /// false → .floating(3)：在普通窗口之上，但在菜单栏/Dock 之下（不打扰系统 UI）
    /// true  → .statusBar(25)：连菜单栏一起盖住
    var coverMenuBar: Bool {
        get { d.bool(forKey: "coverMenuBar") }
        set { d.set(newValue, forKey: "coverMenuBar"); notify() }
    }

    var panelLevel: PanelLevel { coverMenuBar ? .statusBar : .floating }

    var hideInScreenShare: Bool {
        get { d.bool(forKey: "hideInScreenShare") }
        set {
            guard newValue != hideInScreenShare else { return }
            d.set(newValue, forKey: "hideInScreenShare")
            notify()
        }
    }

    var windowSharingType: NSWindow.SharingType { hideInScreenShare ? .none : .readOnly }

    /// 是否在程序坞（Dock）和 ⌘Tab 里显示。
    /// 关掉就是纯菜单栏 App（更安静）；打开则像个普通 App，更好找。
    var showInDock: Bool {
        get { d.bool(forKey: "showInDock") }
        set { d.set(newValue, forKey: "showInDock"); notify() }
    }

    // MARK: - 悬浮球

    var showFloatingBall: Bool {
        get { d.bool(forKey: "showFloatingBall") }
        set { d.set(newValue, forKey: "showFloatingBall"); notify() }
    }

    /// "left" 或 "right"
    var ballEdge: String {
        get { d.string(forKey: "ballEdge") ?? "right" }
        set { d.set(newValue, forKey: "ballEdge"); notify() }
    }

    // MARK: - 启动行为

    /// "library" 打开笔记目录，"restore" 恢复上次打开的笔记。
    var launchBehavior: String {
        get { d.string(forKey: "launchBehavior") == "restore" ? "restore" : "library" }
        set { d.set(newValue == "restore" ? "restore" : "library", forKey: "launchBehavior"); notify() }
    }

    var collapseOnLaunch: Bool {
        get { d.bool(forKey: "collapseOnLaunch") }
        set { d.set(newValue, forKey: "collapseOnLaunch"); notify() }
    }

    var launchAtLogin: Bool {
        get { LaunchAtLogin.isEnabled }
        set {
            let ok = LaunchAtLogin.setEnabled(newValue)
            d.set(newValue && ok, forKey: "launchAtLogin")
            notify()
        }
    }

    /// 开机自启是否可用（未正式签名/未放到 Applications 时会失败）
    var launchAtLoginAvailable: Bool { LaunchAtLogin.isAvailable }

    // MARK: - 段落字样

    var noteFontSize: Double {
        get { baseFontSize(globalTextStyles) }
        set {
            guard newValue.isFinite else { return }
            let size = TextStyleSlot.body.boundedSize(newValue)
            var styles = globalTextStyles
            styles[TextStyleSlot.body.rawValue, default: .init()].size = size
            writeTextStyles(styles, key: "globalTextStyles")
            d.set(size, forKey: "noteFontSize")
            notify()
        }
    }

    var noteFontFamily: String {
        get { baseFontFamily(globalTextStyles) }
        set {
            guard let family = TextStyleOverride.validFamily(newValue) else { return }
            var styles = globalTextStyles
            styles[TextStyleSlot.body.rawValue, default: .init()].family = family
            writeTextStyles(styles, key: "globalTextStyles")
            d.set(family, forKey: "noteFontFamily")
            notify()
        }
    }

    private var globalTextStyles: [String: TextStyleOverride] {
        readTextStyles(key: "globalTextStyles")
    }

    private func baseFontFamily(_ styles: [String: TextStyleOverride]) -> String {
        styles[TextStyleSlot.body.rawValue]?.family
            ?? TextStyleOverride.validFamily(d.string(forKey: "noteFontFamily"))
            ?? "system"
    }

    private func baseFontSize(_ styles: [String: TextStyleOverride]) -> Double {
        let size = styles[TextStyleSlot.body.rawValue]?.size ?? d.double(forKey: "noteFontSize")
        return TextStyleSlot.body.boundedSize(size.isFinite ? size : 16)
    }

    private func readTextStyles(key: String) -> [String: TextStyleOverride] {
        guard let data = d.data(forKey: key) ?? d.string(forKey: key)?.data(using: .utf8),
              let values = try? JSONDecoder().decode([String: TextStyleOverride].self, from: data)
        else { return [:] }
        var styles: [String: TextStyleOverride] = [:]
        for slot in TextStyleSlot.allCases {
            guard let change = values[slot.rawValue] else { continue }
            var style = TextStyleOverride()
            style.apply(change, slot: slot)
            if !style.isEmpty { styles[slot.rawValue] = style }
        }
        return styles
    }

    private func writeTextStyles(_ styles: [String: TextStyleOverride], key: String) {
        if let data = try? JSONEncoder().encode(styles) { d.set(data, forKey: key) }
    }

    private func noteTextStyleOverrides(for id: String) -> [String: TextStyleOverride] {
        let key = "textStyles.\(id)"
        if d.object(forKey: key) != nil { return readTextStyles(key: key) }
        var body = TextStyleOverride()
        body.apply(.init(family: d.string(forKey: "fontFamily.\(id)"),
                         size: d.object(forKey: "fontSize.\(id)") as? Double), slot: .body)
        return body.isEmpty ? [:] : [TextStyleSlot.body.rawValue: body]
    }

    func textStyles(for id: String) -> [String: ResolvedTextStyle] {
        let local = noteTextStyleOverrides(for: id)
        let global = globalTextStyles
        let baseFamily = baseFontFamily(global)
        let baseSize = baseFontSize(global)
        return Dictionary(uniqueKeysWithValues: TextStyleSlot.allCases.map { slot in
            let own = local[slot.rawValue]
            let fallback = global[slot.rawValue]
            let family = own?.family ?? fallback?.family ?? baseFamily
            let size = own?.size ?? fallback?.size ?? slot.defaultSize(from: baseSize)
            return (slot.rawValue, ResolvedTextStyle(
                family: family, cssFamily: FontCatalog.css(for: family), size: size,
                bold: own?.bold ?? fallback?.bold ?? slot.defaultBold,
                italic: own?.italic ?? fallback?.italic ?? false,
                color: own?.color ?? fallback?.color ?? "default",
                inheritsFamily: own?.family == nil, inheritsSize: own?.size == nil, own: own != nil,
                minSize: slot.sizeRange.lowerBound, maxSize: slot.sizeRange.upperBound
            ))
        })
    }

    func changeTextStyle(for id: String, slot: TextStyleSlot, using change: TextStyleOverride) {
        var styles = noteTextStyleOverrides(for: id)
        var style = styles[slot.rawValue, default: .init()]
        style.apply(change, slot: slot)
        styles[slot.rawValue] = style.isEmpty ? nil : style
        writeTextStyles(styles, key: "textStyles.\(id)")
        notify()
    }

    func resetTextStyle(for id: String, slot: TextStyleSlot) {
        var styles = noteTextStyleOverrides(for: id)
        styles.removeValue(forKey: slot.rawValue)
        // 保留空 JSON，避免移除最后一个覆盖时重新套用旧版正文字样。
        writeTextStyles(styles, key: "textStyles.\(id)")
        notify()
    }

    func promoteTextStyles(for id: String) {
        let local = noteTextStyleOverrides(for: id)
        var global = globalTextStyles
        for slot in TextStyleSlot.allCases {
            guard let style = local[slot.rawValue] else { continue }
            global[slot.rawValue, default: .init()].apply(style, slot: slot)
        }
        writeTextStyles(global, key: "globalTextStyles")
        d.set(baseFontFamily(global), forKey: "noteFontFamily")
        d.set(baseFontSize(global), forKey: "noteFontSize")
        notify()
    }

    /// 外观由稳定身份管理，旧版字样仍由文件名索引。
    func migrateNoteAppearance(from oldID: String, to newID: String) {
        for prefix in ["textStyles", "fontFamily", "fontSize"] {
            let oldKey = "\(prefix).\(oldID)"
            d.set(d.object(forKey: oldKey), forKey: "\(prefix).\(newID)")
            d.removeObject(forKey: oldKey)
        }
    }

    // MARK: - 划词捕获行为

    /// "daily" = 静默存入今日笔记（默认，不打断阅读）
    /// "window" = 每条摘录弹一个新窗口
    var captureMode: String {
        get { d.string(forKey: "captureMode") ?? "daily" }
        set { d.set(newValue, forKey: "captureMode"); notify() }
    }

    var captureToDailyNote: Bool { captureMode == "daily" }

    // MARK: - 默认笔记外观

    var noteAppearanceDefaults: NoteAppearance.Defaults {
        get {
            .init(background: d.string(forKey: "noteBackground") ?? "none",
                  theme: NoteAppearance.validTheme(d.string(forKey: "noteTheme")) ?? "auto",
                  opacity: NoteAppearance.validOpacity(d.object(forKey: "noteOpacity") as? Double) ?? 1)
        }
        set {
            let value = NoteAppearance.Defaults(background: newValue.background,
                                                theme: NoteAppearance.validTheme(newValue.theme) ?? "auto",
                                                opacity: NoteAppearance.validOpacity(newValue.opacity) ?? 1)
            guard value != noteAppearanceDefaults else { return }
            d.set(value.background, forKey: "noteBackground")
            d.set(value.theme, forKey: "noteTheme")
            d.set(value.opacity, forKey: "noteOpacity")
            NotificationCenter.default.post(name: Self.noteAppearanceDefaultsDidChange, object: self)
        }
    }

    /// 沿用既有全局背景键，设置页与兼容自检调用走同一份默认值。
    var noteBackground: String {
        get { noteAppearanceDefaults.background }
        set { noteAppearanceDefaults.background = newValue }
    }

    // MARK: - 存储位置

    /// nil 使用 Documents 下的默认位置。实际切换由 AppDelegate 协调。
    var notesDirectoryPath: String? {
        get { d.string(forKey: "notesDirectoryPath").flatMap { $0.isEmpty ? nil : $0 } }
        set {
            guard newValue != notesDirectoryPath else { return }
            d.set(newValue, forKey: "notesDirectoryPath")
            notify()
        }
    }

    // MARK: - 首次启动

    var hasOnboarded: Bool {
        get { d.bool(forKey: "hasOnboarded") }
        set { d.set(newValue, forKey: "hasOnboarded") }
    }
}

// MARK: - 开机自启

enum LaunchAtLogin {

    static var isAvailable: Bool {
        // 未打包运行（swift run）时没有 bundle 标识，直接不可用
        Bundle.main.bundleIdentifier != nil
    }

    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    /// 返回是否设置成功
    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        guard isAvailable else {
            NSLog("[LaunchAtLogin] 无 bundle id，跳过")
            return false
        }
        do {
            if on {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            return true
        } catch {
            // 常见原因：App 不在 /Applications 下，或未用开发者证书签名
            NSLog("[LaunchAtLogin] 设置失败: \(error.localizedDescription)")
            return false
        }
    }

    /// 给用户看的状态说明
    static var statusDescription: String {
        guard isAvailable else { return L10n.text("不可用（未打包运行）") }
        switch SMAppService.mainApp.status {
        case .enabled: return L10n.text("已开启")
        case .notRegistered: return L10n.text("未开启")
        case .requiresApproval: return L10n.text("需要在「系统设置 › 通用 › 登录项」中批准")
        case .notFound: return L10n.text("不可用（请把 App 移到「应用程序」文件夹）")
        @unknown default: return L10n.text("未知状态")
        }
    }
}
