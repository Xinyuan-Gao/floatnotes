import Darwin
import Foundation

enum EdgeTabSide: String, Codable, CaseIterable, Sendable {
    case left, right
}

enum EdgeTabKind: String, Codable, Sendable {
    case note, aiAction
}

struct EdgeAIActionConfig: Codable, Equatable, Sendable {
    enum Preset: String, Codable, CaseIterable, Sendable {
        case summarize, translate, custom
    }

    var preset: Preset
    var customPrompt: String? = nil

    var normalized: Self? {
        let prompt = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        if preset == .custom, prompt?.isEmpty != false { return nil }
        if let prompt, prompt.utf8.count > 16_384 { return nil }
        return .init(preset: preset, customPrompt: prompt?.isEmpty == true ? nil : prompt)
    }
}

enum EdgeTabColorToken: Equatable, Codable, Sendable {
    case autoFromBackground
    case custom(String)

    var hexValue: String? {
        guard case .custom(let raw) = self, raw.utf8.count == 7, raw.hasPrefix("#"),
              raw.utf8.dropFirst().allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return raw.uppercased()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let token = try container.decode(String.self)
        if token == "autoFromBackground" {
            self = .autoFromBackground
        } else if let hex = Self.custom(token).hexValue {
            self = .custom(hex)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid tab color")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .autoFromBackground:
            try container.encode("autoFromBackground")
        case .custom:
            guard let hexValue else { throw EdgeTabStore.StoreError.invalidValue }
            try container.encode(hexValue)
        }
    }
}

enum EdgeTabTriggerMode: String, Codable, Sendable {
    case hoverAndClick, clickOnly
}

enum EdgeFloatingBallMode: String, Codable, CaseIterable, Sendable {
    case dockedTail, independent, hidden
}

enum EdgeEarStyle: String, Codable, CaseIterable, Sendable {
    case tornPaper, ribbonBookmark, watercolorXuan, jadePlaque
}

enum EdgeEarPresentation: String, Codable, CaseIterable, Sendable {
    case horizontalWave, horizontalDrawer, horizontalGlass, verticalSpine

    private var metrics: (rest: CGFloat, pull: CGFloat, height: CGFloat, response: TimeInterval) {
        switch self {
        case .horizontalWave: (18, 196, 38, 0.110)
        case .horizontalDrawer: (128, 196, 34, 0.240)
        case .horizontalGlass: (120, 188, 32, 0.360)
        case .verticalSpine: (30, 42, 0, 0.170)
        }
    }

    var restWidth: CGFloat { metrics.rest }
    var pullWidth: CGFloat { metrics.pull }
    /// Horizontal rows have a fixed height. A spine follows its caption length.
    var height: CGFloat { metrics.height }
    var responseTime: TimeInterval { metrics.response }
    var waveRadius: CGFloat { 96 }
    var isHorizontal: Bool { self != .verticalSpine }

    func widths(isControl: Bool) -> (rest: CGFloat, pull: CGFloat) {
        guard isHorizontal && isControl else { return (restWidth, pullWidth) }
        // Only the narrow wave tab needs to extend to show a control title.
        return (restWidth, max(restWidth, 84))
    }
}

struct EdgeTabItem: Identifiable, Codable, Equatable, Sendable {
    var tabID = UUID()
    var libraryID: UUID
    var noteID: UUID
    var tabKind: EdgeTabKind = .note
    var label: String
    var colorToken: EdgeTabColorToken = .autoFromBackground
    var preferredEdge: EdgeTabSide = .right
    var orderIndex: Int = 0
    var displayKey: String
    var boundAppBundleIDs: [String] = []
    var aiAction: EdgeAIActionConfig? = nil

    var id: UUID { tabID }
    var isAvailableInRail: Bool { tabKind == .note || aiAction != nil }
    var identity: NoteAppearanceIdentity {
        .init(libraryID: libraryID, noteID: noteID)
    }

    static func canonicalAppBundleID(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        return value
    }

    static func normalizedAppBindings(_ ids: [String], ownBundleID: String? = Bundle.main.bundleIdentifier) -> [String] {
        let own = canonicalAppBundleID(ownBundleID)
        var seen: Set<String> = []
        return ids.compactMap { raw in
            guard let id = canonicalAppBundleID(raw), id != own, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    func isVisible(in activeContextBundleID: String?) -> Bool {
        if boundAppBundleIDs.isEmpty { return true }
        guard let id = Self.canonicalAppBundleID(activeContextBundleID) else { return false }
        return boundAppBundleIDs.contains(id)
    }

    static func isValidLabel(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .newlines) == nil,
              trimmed.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control })
        else { return false }
        if (2...4).contains(trimmed.count) { return true }
        guard trimmed.count == 1, let character = trimmed.first else { return false }
        return character.unicodeScalars.contains { scalar in
            (scalar.value > 127 && scalar.properties.isEmoji) || scalar.value == 0x20E3
        }
    }

    static func defaultLabel(for title: String) -> String {
        let candidate = String(title.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(4))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidLabel(candidate) { return candidate }
        if isValidLabel(candidate + "页") { return candidate + "页" }
        return "便签"
    }
}

extension EdgeTabItem {
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        tabID = try saved.decode(UUID.self, forKey: .tabID)
        libraryID = try saved.decode(UUID.self, forKey: .libraryID)
        noteID = try saved.decode(UUID.self, forKey: .noteID)
        tabKind = try saved.decode(EdgeTabKind.self, forKey: .tabKind)
        label = try saved.decode(String.self, forKey: .label)
        colorToken = try saved.decode(EdgeTabColorToken.self, forKey: .colorToken)
        preferredEdge = try saved.decode(EdgeTabSide.self, forKey: .preferredEdge)
        orderIndex = try saved.decode(Int.self, forKey: .orderIndex)
        displayKey = try saved.decode(String.self, forKey: .displayKey)
        boundAppBundleIDs = try saved.decodeIfPresent([String].self, forKey: .boundAppBundleIDs) ?? []
        aiAction = try saved.decodeIfPresent(EdgeAIActionConfig.self, forKey: .aiAction)
    }
}

struct DisplayAnchor: Codable, Equatable, Sendable {
    var libraryID: UUID
    var displayKey: String
    var preferredEdge: EdgeTabSide = .right
    /// The top of the column, as a fraction measured down from the safe area's top.
    var normalizedY: Double = 0.42
    var triggerMode: EdgeTabTriggerMode = .hoverAndClick
    var ballMode: EdgeFloatingBallMode = .dockedTail
    var modeVersion = 1
    var updatedAt = Date()
}

struct EdgeTabPreferences: Codable, Equatable, Sendable {
    var ballMode: EdgeFloatingBallMode = .dockedTail
    var lastVisibleBallMode: EdgeFloatingBallMode = .dockedTail
    var triggerMode: EdgeTabTriggerMode = .hoverAndClick
    var compactTabs = false
    var pausedBundleIDs: Set<String> = []
    var earStyle: EdgeEarStyle = .tornPaper
    var earPresentation: EdgeEarPresentation = .horizontalWave

    init(ballMode: EdgeFloatingBallMode = .dockedTail, lastVisibleBallMode: EdgeFloatingBallMode = .dockedTail,
         triggerMode: EdgeTabTriggerMode = .hoverAndClick, compactTabs: Bool = false,
         pausedBundleIDs: Set<String> = [], earStyle: EdgeEarStyle = .tornPaper,
         earPresentation: EdgeEarPresentation = .horizontalWave) {
        self.ballMode = ballMode
        self.lastVisibleBallMode = lastVisibleBallMode
        self.triggerMode = triggerMode
        self.compactTabs = compactTabs
        self.pausedBundleIDs = pausedBundleIDs
        self.earStyle = earStyle
        self.earPresentation = earPresentation
    }

    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        ballMode = try saved.decode(EdgeFloatingBallMode.self, forKey: .ballMode)
        lastVisibleBallMode = try saved.decode(EdgeFloatingBallMode.self, forKey: .lastVisibleBallMode)
        triggerMode = try saved.decode(EdgeTabTriggerMode.self, forKey: .triggerMode)
        compactTabs = try saved.decode(Bool.self, forKey: .compactTabs)
        pausedBundleIDs = try saved.decode(Set<String>.self, forKey: .pausedBundleIDs)
        earStyle = try saved.decodeIfPresent(EdgeEarStyle.self, forKey: .earStyle) ?? .tornPaper
        earPresentation = try saved.decodeIfPresent(EdgeEarPresentation.self, forKey: .earPresentation) ?? .verticalSpine
    }
}

/// Private, versioned state. Display changes only affect effective layout until a user
/// operation commits an anchor or reorder, leaving persisted display preferences intact.
final class EdgeTabStore: @unchecked Sendable {
    enum StoreError: LocalizedError {
        case invalidValue
        case staleTab
        case unsupportedMetadata

        var errorDescription: String? {
            switch self {
            case .invalidValue: return "标签简称、颜色或位置无效。"
            case .staleTab: return "这枚标签已被移除或替换。请重新打开菜单。"
            case .unsupportedMetadata: return "无法读取这份版本的标签配置。原设置已保留。"
            }
        }
    }

    private struct State: Codable, Equatable {
        var version = 1
        var items: [EdgeTabItem] = []
        var anchors: [DisplayAnchor] = []
        var preferences: EdgeTabPreferences
    }

    private struct AnchorIdentifier: Hashable {
        let libraryID: UUID
        let displayKey: String
    }

    private let directory: URL
    private let file: URL
    private let ownBundleID: String?
    private let lock = NSLock()
    private var cached: State
    private let loadError: Error?

    init(directory: URL = EdgeTabStore.privateDirectory(), legacyBallVisible: Bool,
         ownBundleID: String? = Bundle.main.bundleIdentifier) {
        self.directory = directory
        self.file = directory.appendingPathComponent("edge-tabs.json")
        self.ownBundleID = ownBundleID
        let defaults = State(preferences: .init(ballMode: legacyBallVisible ? .dockedTail : .hidden))
        do {
            let contents = try Data(contentsOf: file)
            guard var loaded = try? JSONDecoder().decode(State.self, from: contents), Self.valid(loaded)
            else { throw StoreError.unsupportedMetadata }
            for index in loaded.items.indices {
                let ids = loaded.items[index].boundAppBundleIDs
                loaded.items[index].boundAppBundleIDs = EdgeTabItem.normalizedAppBindings(ids, ownBundleID: ownBundleID)
            }
            self.cached = loaded
            self.loadError = nil
        } catch {
            self.cached = defaults
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain,
               error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError {
                self.loadError = nil
            } else {
                self.loadError = error
            }
        }
    }

    static func privateDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["FLOATNOTES_EDGE_TABS_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return NoteAppearanceStore.privateDirectory().appendingPathComponent("edge-tabs", isDirectory: true)
    }

    var preferences: EdgeTabPreferences { lock.withLock { cached.preferences } }

    func items(in libraryID: UUID) -> [EdgeTabItem] {
        lock.withLock {
            cached.items.filter { $0.libraryID == libraryID }.sorted {
                if $0.orderIndex != $1.orderIndex { return $0.orderIndex < $1.orderIndex }
                return $0.tabID.uuidString < $1.tabID.uuidString
            }
        }
    }

    func item(for identity: NoteAppearanceIdentity) -> EdgeTabItem? {
        lock.withLock { cached.items.first { $0.identity == identity } }
    }

    func anchor(libraryID: UUID, displayKey: String) -> DisplayAnchor? {
        lock.withLock { cached.anchors.first { $0.libraryID == libraryID && $0.displayKey == displayKey } }
    }

    @discardableResult
    func upsert(_ item: EdgeTabItem) throws -> Bool {
        try change { state in
            guard var value = Self.normalized(item) else { throw StoreError.invalidValue }
            value.boundAppBundleIDs = EdgeTabItem.normalizedAppBindings(value.boundAppBundleIDs, ownBundleID: ownBundleID)
            if let index = state.items.firstIndex(where: { $0.identity == value.identity }) {
                guard state.items[index].tabKind == value.tabKind else { throw StoreError.invalidValue }
                value.tabID = state.items[index].tabID
                state.items[index] = value
            } else {
                guard !state.items.contains(where: { $0.tabID == value.tabID }) else { throw StoreError.invalidValue }
                state.items.append(value)
            }
        }
    }

    @discardableResult
    func updateBindings(_ ids: [String], for identity: NoteAppearanceIdentity, expectedTabID: UUID) throws -> Bool {
        try change { state in
            guard let index = state.items.firstIndex(where: { $0.identity == identity && $0.tabID == expectedTabID })
            else { throw StoreError.staleTab }
            state.items[index].boundAppBundleIDs = EdgeTabItem.normalizedAppBindings(ids, ownBundleID: ownBundleID)
        }
    }

    @discardableResult
    func remove(_ identity: NoteAppearanceIdentity) throws -> Bool {
        try change { $0.items.removeAll { $0.tabKind == .note && $0.identity == identity } }
    }

    @discardableResult
    func removeAIAction(_ identity: NoteAppearanceIdentity, expectedTabID: UUID) throws -> Bool {
        try change { state in
            guard let index = state.items.firstIndex(where: {
                $0.tabKind == .aiAction && $0.identity == identity && $0.tabID == expectedTabID
            }) else { throw StoreError.staleTab }
            state.items.remove(at: index)
        }
    }

    /// Accepts only still-live rows from the staged layout. A concurrent settings edit
    /// keeps its label and color, and removal or replacement aborts the full batch.
    @discardableResult
    func updatePlacement(anchor: DisplayAnchor? = nil, items: [EdgeTabItem]) throws -> Bool {
        try change { state in
            let libraryID = anchor?.libraryID ?? items.first?.libraryID
            guard Set(items.map(\.identity)).count == items.count,
                  items.allSatisfy({ $0.libraryID == libraryID && $0.orderIndex >= 0 && !$0.displayKey.isEmpty })
            else { throw StoreError.invalidValue }
            for item in items {
                guard let index = state.items.firstIndex(where: {
                    $0.identity == item.identity && $0.tabID == item.tabID && $0.tabKind == item.tabKind
                })
                else { throw StoreError.staleTab }
                state.items[index].displayKey = item.displayKey
                state.items[index].preferredEdge = item.preferredEdge
                state.items[index].orderIndex = item.orderIndex
            }
            if var anchor {
                guard Self.valid(anchor) else { throw StoreError.invalidValue }
                anchor.triggerMode = state.preferences.triggerMode
                anchor.ballMode = state.preferences.ballMode
                if let index = state.anchors.firstIndex(where: {
                    $0.libraryID == anchor.libraryID && $0.displayKey == anchor.displayKey
                }) {
                    let current = state.anchors[index]
                    if current.preferredEdge != anchor.preferredEdge || current.normalizedY != anchor.normalizedY {
                        state.anchors[index] = anchor
                    }
                } else {
                    state.anchors.append(anchor)
                }
            }
        }
    }

    @discardableResult
    func setPreferences(_ value: EdgeTabPreferences) throws -> Bool {
        try change { state in
            var preferences = value
            preferences.lastVisibleBallMode = value.ballMode == .hidden
                ? state.preferences.lastVisibleBallMode : value.ballMode
            state.preferences = preferences
            for index in state.anchors.indices {
                state.anchors[index].triggerMode = preferences.triggerMode
                state.anchors[index].ballMode = preferences.ballMode
            }
        }
    }

    private func change(_ edit: (inout State) throws -> Void) throws -> Bool {
        try lock.withLock {
            if let loadError { throw loadError }
            var next = cached
            try edit(&next)
            guard next != cached else { return false }
            try write(next)
            cached = next
            return true
        }
    }

    private static func normalized(_ item: EdgeTabItem, allowReservedAction: Bool = false) -> EdgeTabItem? {
        var value = item
        value.label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard EdgeTabItem.isValidLabel(value.label), value.orderIndex >= 0, !value.displayKey.isEmpty else { return nil }
        if case .custom = value.colorToken {
            guard let hex = value.colorToken.hexValue else { return nil }
            value.colorToken = .custom(hex)
        }
        switch value.tabKind {
        case .note:
            guard value.aiAction == nil else { return nil }
        case .aiAction:
            if let action = value.aiAction {
                guard let normalized = action.normalized else { return nil }
                value.aiAction = normalized
            } else if !allowReservedAction {
                return nil
            }
        }
        return value
    }

    private static func valid(_ anchor: DisplayAnchor) -> Bool {
        !anchor.displayKey.isEmpty && (0...1).contains(anchor.normalizedY) && anchor.modeVersion == 1
    }

    private static func valid(_ state: State) -> Bool {
        let anchors = state.anchors.map { AnchorIdentifier(libraryID: $0.libraryID, displayKey: $0.displayKey) }
        return state.version == 1 && state.preferences.lastVisibleBallMode != .hidden
            && state.items.allSatisfy { normalized($0, allowReservedAction: true) == $0 }
            && state.anchors.allSatisfy {
                valid($0) && $0.triggerMode == state.preferences.triggerMode && $0.ballMode == state.preferences.ballMode
            }
            && Set(state.items.map(\.tabID)).count == state.items.count
            && Set(state.items.map(\.identity)).count == state.items.count
            && Set(anchors).count == anchors.count
    }

    private func write(_ state: State) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(state)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let staged = directory.appendingPathComponent(".edge-tabs-\(UUID()).tmp")
        let descriptor = Darwin.open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: staged)
        }
        try handle.write(contentsOf: bytes)
        try handle.close()
        guard Darwin.rename(staged.path, file.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
