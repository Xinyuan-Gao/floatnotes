import Darwin
import Foundation

enum DraftState: String, Codable, CaseIterable, Hashable, Sendable {
    case temporary, pending, trash, kept, archived

    var label: String {
        switch self {
        case .temporary: return L10n.text("临时")
        case .pending: return L10n.text("待整理")
        case .trash: return L10n.text("废纸篓")
        case .kept: return L10n.text("已保留")
        case .archived: return L10n.text("已归档")
        }
    }
}

enum DraftProtectionReason: String, CaseIterable, Hashable, Sendable {
    case activeEditor, sendingSnapshot, inFlightOperation, formalNote, recovery, undoHistory, otherDraft

    var label: String {
        switch self {
        case .activeEditor: return L10n.text("正在编辑")
        case .sendingSnapshot: return L10n.text("正在使用的发送快照")
        case .inFlightOperation: return L10n.text("进行中的事务")
        case .formalNote: return L10n.text("正式笔记")
        case .recovery: return L10n.text("恢复区")
        case .undoHistory: return L10n.text("Undo 历史")
        case .otherDraft: return L10n.text("其他草稿")
        }
    }

    var preventsEditingTransition: Bool {
        switch self {
        case .activeEditor, .sendingSnapshot, .inFlightOperation: return true
        case .formalNote, .recovery, .undoHistory, .otherDraft: return false
        }
    }
}

struct DraftAsset: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var filename: String
    var redactedFilename: String?
    var useRedacted: Bool
    var caption: String?
    var figureNumber: Int?

    init(id: UUID = UUID(), filename: String, redactedFilename: String? = nil,
         useRedacted: Bool = false, caption: String? = nil, figureNumber: Int? = nil) {
        self.id = id
        self.filename = filename
        self.redactedFilename = redactedFilename
        self.useRedacted = useRedacted
        self.caption = caption
        self.figureNumber = figureNumber
    }

    var selectedFilename: String? { useRedacted ? redactedFilename : filename }
    var allFilenames: Set<String> { Set([filename, redactedFilename].compactMap { $0 }) }
}

struct DraftSource: Codable, Equatable, Sendable {
    var appName: String? = nil
    var url: String? = nil
    var includeCapturedAt: Bool = true
    var includeApp: Bool = false
    var includeURL: Bool = false
}

struct DraftArchiveTarget: Codable, Equatable, Sendable {
    let noteID: String
    let operationID: UUID
}

enum DraftArchiveChoice: Equatable, Sendable {
    case append(String)
    case create(String)

    var title: String {
        switch self {
        case .append(let title), .create(let title): return title
        }
    }
}

struct DraftEdit: Equatable, Sendable {
    var title: String
    var body: String
    var assets: [DraftAsset]
    var source: DraftSource
    var aiLabels: [String]
    var isAIGenerated: Bool
}

struct DraftRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let libraryID: UUID
    fileprivate(set) var revision: UUID
    var title: String
    var body: String
    var assets: [DraftAsset]
    var source: DraftSource
    var aiLabels: [String]
    var isAIGenerated: Bool
    fileprivate(set) var state: DraftState
    let capturedAt: Date
    fileprivate(set) var lastSubstantiveEditAt: Date
    fileprivate(set) var stateEnteredAt: Date
    fileprivate(set) var deferUntil: Date?
    fileprivate(set) var archiveTarget: DraftArchiveTarget?
    fileprivate(set) var previousStateBeforeTrash: DraftState?

    init(id: UUID = UUID(), libraryID: UUID, title: String, body: String,
         assets: [DraftAsset] = [], source: DraftSource = .init(), aiLabels: [String] = [],
         isAIGenerated: Bool = false, state: DraftState = .temporary, now: Date = Date()) {
        self.id = id
        self.libraryID = libraryID
        revision = UUID()
        self.title = title
        self.body = body
        self.assets = assets
        self.source = source
        self.aiLabels = aiLabels
        self.isAIGenerated = isAIGenerated
        self.state = state
        capturedAt = now
        lastSubstantiveEditAt = now
        stateEnteredAt = now
    }

    static func legacy(libraryID: UUID, title: String, body: String, assets: [DraftAsset] = [],
                       now: Date = Date()) -> Self {
        .init(libraryID: libraryID, title: title, body: body, assets: assets, state: .kept, now: now)
    }

    var edit: DraftEdit {
        .init(title: title, body: body, assets: assets, source: source, aiLabels: aiLabels,
              isAIGenerated: isAIGenerated)
    }

    var deadline: Date? {
        let start: Date
        let interval: TimeInterval
        switch state {
        case .temporary: (start, interval) = (lastSubstantiveEditAt, DraftLifecycle.temporaryInterval)
        case .pending: (start, interval) = (stateEnteredAt, DraftLifecycle.pendingInterval)
        case .trash: (start, interval) = (stateEnteredAt, DraftLifecycle.trashInterval)
        case .kept, .archived: return nil
        }
        let calculated = start.addingTimeInterval(interval)
        return max(calculated, deferUntil ?? calculated)
    }

    var referencedAttachments: Set<String> { attachmentNames(conservative: true) }
    var requiredAttachmentNames: Set<String> { attachmentNames(conservative: false) }

    private func attachmentNames(conservative: Bool) -> Set<String> {
        assets.reduce(into: DraftAttachmentReferences.inMarkdown(body, conservative: conservative)) { names, asset in
            names.formUnion(asset.allFilenames.filter(DraftAttachmentReferences.validFilename))
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, libraryID, revision, title, body, assets, source, aiLabels, isAIGenerated, state
        case capturedAt, lastSubstantiveEditAt, stateEnteredAt, deferUntil, archiveTarget, previousStateBeforeTrash
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        libraryID = try values.decode(UUID.self, forKey: .libraryID)
        revision = try values.decodeIfPresent(UUID.self, forKey: .revision) ?? id
        title = try values.decode(String.self, forKey: .title)
        body = try values.decode(String.self, forKey: .body)
        assets = try values.decodeIfPresent([DraftAsset].self, forKey: .assets) ?? []
        source = try values.decodeIfPresent(DraftSource.self, forKey: .source) ?? .init()
        aiLabels = try values.decodeIfPresent([String].self, forKey: .aiLabels) ?? []
        isAIGenerated = try values.decodeIfPresent(Bool.self, forKey: .isAIGenerated) ?? false
        state = try values.decodeIfPresent(DraftState.self, forKey: .state) ?? .kept
        capturedAt = try values.decodeIfPresent(Date.self, forKey: .capturedAt) ?? .distantPast
        lastSubstantiveEditAt = try values.decodeIfPresent(Date.self, forKey: .lastSubstantiveEditAt) ?? capturedAt
        stateEnteredAt = try values.decodeIfPresent(Date.self, forKey: .stateEnteredAt) ?? capturedAt
        deferUntil = try values.decodeIfPresent(Date.self, forKey: .deferUntil)
        archiveTarget = try values.decodeIfPresent(DraftArchiveTarget.self, forKey: .archiveTarget)
        previousStateBeforeTrash = try values.decodeIfPresent(DraftState.self, forKey: .previousStateBeforeTrash)
    }
}

struct DraftCleanupPermit: Equatable, Sendable {
    fileprivate let libraryID: UUID
    fileprivate let draftID: UUID
    fileprivate let revision: UUID
}

enum DraftCommand: Sendable {
    case save(DraftEdit)
    case keep
    case makeTemporary
    case postpone(until: Date)
    case trash
    case restore
    case archive(DraftArchiveTarget, edit: DraftEdit?)
    case advance(to: DraftState)
    case purge(DraftCleanupPermit)
}

enum DraftLifecycleError: LocalizedError, Equatable {
    case missing
    case conflict
    case invalidState
    case invalidContent
    case protected
    case unsafePath

    var errorDescription: String? {
        switch self {
        case .missing: return L10n.text("这条草稿已移走或删除。请刷新待整理列表。")
        case .conflict: return L10n.text("草稿版本已变化。请重新确认内容，当前磁盘版本已保留。")
        case .invalidState: return L10n.text("这条草稿的当前状态无法执行该操作。")
        case .invalidContent: return L10n.text("请填写单行标题，并检查图文件名与脱敏版本。")
        case .protected: return L10n.text("正在使用的素材或引用仍在保护这条草稿。")
        case .unsafePath: return L10n.text("草稿元数据目录或文件异常，请检查存储位置。")
        }
    }
}

enum DraftLifecycle {
    static let temporaryInterval: TimeInterval = 7 * 24 * 60 * 60
    static let pendingInterval: TimeInterval = 72 * 60 * 60
    static let trashInterval: TimeInterval = 30 * 24 * 60 * 60

    static func authorizeCleanup(_ draft: DraftRecord, now: Date, protection: Set<DraftProtectionReason>,
                                 firstConfirmed: Bool, secondConfirmed: Bool) -> DraftCleanupPermit? {
        guard firstConfirmed, secondConfirmed, canPurge(draft, now: now, protection: protection) else { return nil }
        return .init(libraryID: draft.libraryID, draftID: draft.id, revision: draft.revision)
    }

    static func canPurge(_ draft: DraftRecord, now: Date, protection: Set<DraftProtectionReason>) -> Bool {
        draft.state == .trash && protection.isEmpty && expired(draft, now: now)
    }

    static func validate(_ draft: DraftRecord) throws {
        let trimmed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalarStateIsFinite = [draft.capturedAt, draft.lastSubstantiveEditAt, draft.stateEnteredAt]
            .allSatisfy { $0.timeIntervalSinceReferenceDate.isFinite }
            && (draft.deferUntil?.timeIntervalSinceReferenceDate.isFinite ?? true)
        let assetsValid = Set(draft.assets.map(\.id)).count == draft.assets.count && draft.assets.allSatisfy {
            $0.allFilenames.allSatisfy(DraftAttachmentReferences.validFilename)
                && $0.selectedFilename != nil && ($0.figureNumber.map { (1...10_000).contains($0) } ?? true)
        }
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              scalarStateIsFinite, assetsValid else { throw DraftLifecycleError.invalidContent }
    }

    static func applying(_ command: DraftCommand, to before: DraftRecord, now: Date = Date(),
                         protection: Set<DraftProtectionReason> = []) throws -> DraftRecord? {
        var next = before
        switch command {
        case .save(let edit):
            guard next.state != .archived, next.state != .trash else { throw DraftLifecycleError.invalidState }
            next.apply(edit)
            guard next != before else { return before }
            refreshEdit(&next, at: now)
        case .keep:
            guard next.state == .temporary || next.state == .pending || next.state == .kept else {
                throw DraftLifecycleError.invalidState
            }
            if next.state != .kept { enter(.kept, in: &next, at: now) }
        case .makeTemporary:
            guard next.state == .kept || next.state == .pending else { throw DraftLifecycleError.invalidState }
            enter(.temporary, in: &next, at: now)
            next.lastSubstantiveEditAt = now
        case .postpone(let until):
            guard next.state == .temporary || next.state == .pending, until > now else {
                throw DraftLifecycleError.invalidState
            }
            if let deadline = next.deadline, until > deadline { next.deferUntil = until }
        case .trash:
            guard next.state != .trash else { return before }
            guard !protection.contains(where: \.preventsEditingTransition) else { throw DraftLifecycleError.protected }
            next.previousStateBeforeTrash = next.state
            enter(.trash, in: &next, at: now)
        case .restore:
            guard next.state == .trash else { throw DraftLifecycleError.invalidState }
            let previous = next.previousStateBeforeTrash
            let restored: DraftState = previous == .kept ? .kept : previous == .archived ? .archived : .temporary
            enter(restored, in: &next, at: now)
            next.previousStateBeforeTrash = nil
            next.lastSubstantiveEditAt = now
        case .archive(let target, let edit):
            guard next.state == .temporary || next.state == .pending || next.state == .kept else {
                throw DraftLifecycleError.invalidState
            }
            if let edit {
                next.apply(edit)
                if next != before { next.lastSubstantiveEditAt = now }
            }
            enter(.archived, in: &next, at: now)
            next.archiveTarget = target
        case .advance(let state):
            guard expired(next, now: now), (next.state == .temporary && state == .pending)
                    || (next.state == .pending && state == .trash) else { throw DraftLifecycleError.invalidState }
            let isBlocked = state == .trash ? !protection.isEmpty : protection.contains(where: \.preventsEditingTransition)
            guard !isBlocked else { throw DraftLifecycleError.protected }
            if state == .trash { next.previousStateBeforeTrash = next.state }
            enter(state, in: &next, at: now)
        case .purge(let permit):
            guard permit.libraryID == next.libraryID, permit.draftID == next.id, permit.revision == next.revision else {
                throw DraftLifecycleError.conflict
            }
            guard canPurge(next, now: now, protection: protection) else { throw DraftLifecycleError.protected }
            return nil
        }
        guard next != before else { return before }
        try validate(next)
        next.revision = UUID()
        return next
    }

    private static func expired(_ draft: DraftRecord, now: Date) -> Bool {
        draft.deadline.map { now >= $0 } ?? false
    }

    private static func refreshEdit(_ draft: inout DraftRecord, at now: Date) {
        draft.lastSubstantiveEditAt = now
        draft.deferUntil = nil
        if draft.state == .pending { enter(.temporary, in: &draft, at: now) }
    }

    private static func enter(_ state: DraftState, in draft: inout DraftRecord, at now: Date) {
        draft.state = state
        draft.stateEnteredAt = now
        draft.deferUntil = nil
    }
}

private extension DraftRecord {
    mutating func apply(_ edit: DraftEdit) {
        let removed = assets.reduce(into: Set<String>()) { $0.formUnion($1.allFilenames) }
            .subtracting(edit.assets.reduce(into: Set<String>()) { $0.formUnion($1.allFilenames) })
        title = edit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        body = DraftAttachmentReferences.removingImages(in: edit.body, filenames: removed)
        assets = edit.assets
        source = edit.source
        aiLabels = edit.aiLabels
        isAIGenerated = edit.isAIGenerated
    }
}

struct DraftMutation: Sendable {
    let url: URL
    let before: Data?
    let after: Data?
    let beforeRecord: DraftRecord?
    let afterRecord: DraftRecord?
    var filename: String { url.lastPathComponent }
}

struct DraftSnapshot: Sendable {
    let record: DraftRecord
    let raw: Data
}

struct DraftScanPlan: Sendable {
    var mutations: [DraftMutation] = []
    var cleanupEligible: Set<UUID> = []
}

/// Authoritative draft records live beside WAL-managed state files. Planners
/// preserve the exact byte preimage and perform no writes.
struct DraftLifecycleStore: Sendable {
    let directory: URL

    func url(libraryID: UUID, id: UUID) -> URL {
        stateDirectory(libraryID).appendingPathComponent("draft-\(id.uuidString).json")
    }

    func entries(in libraryID: UUID) throws -> [DraftRecord] {
        try stored(in: libraryID).map(\.record)
    }

    func protectedReferences(libraryID: UUID, excluding draftID: UUID? = nil) throws -> Set<String> {
        try entries(in: libraryID).reduce(into: Set<String>()) { names, record in
            if record.id != draftID { names.formUnion(record.referencedAttachments) }
        }
    }

    func snapshot(libraryID: UUID, id: UUID) throws -> DraftSnapshot {
        guard try validateDirectories(libraryID),
              let data = try Self.read(url(libraryID: libraryID, id: id)) else { throw DraftLifecycleError.missing }
        return .init(record: try decode(data, libraryID: libraryID, id: id), raw: data)
    }

    func prepareCreate(_ record: DraftRecord) throws -> DraftMutation {
        try DraftLifecycle.validate(record)
        let destination = url(libraryID: record.libraryID, id: record.id)
        if try validateDirectories(record.libraryID), try Self.read(destination) != nil { throw DraftLifecycleError.conflict }
        return .init(url: destination, before: nil, after: try encoder().encode(record),
                     beforeRecord: nil, afterRecord: record)
    }

    func prepare(id: UUID, libraryID: UUID, expectedRevision: UUID, command: DraftCommand,
                 now: Date = Date(), protection: Set<DraftProtectionReason> = []) throws -> DraftMutation? {
        let value = try snapshot(libraryID: libraryID, id: id)
        guard value.record.revision == expectedRevision else { throw DraftLifecycleError.conflict }
        return try outcome(value, command: command, now: now, protection: protection)
    }

    func planScan(libraryID: UUID, now: Date = Date(), autoTrash: Bool,
                  protection: (DraftRecord) throws -> Set<DraftProtectionReason>) throws -> DraftScanPlan {
        var result = DraftScanPlan()
        for snapshot in try stored(in: libraryID) {
            let draft = snapshot.record
            guard let deadline = draft.deadline, now >= deadline else { continue }
            let protected = try protection(draft)
            let command: DraftCommand
            switch draft.state {
            case .temporary:
                guard !protected.contains(where: \.preventsEditingTransition) else { continue }
                command = .advance(to: .pending)
            case .pending:
                guard autoTrash, protected.isEmpty else { continue }
                command = .advance(to: .trash)
            case .trash:
                if protected.isEmpty { result.cleanupEligible.insert(draft.id) }
                continue
            case .kept, .archived: continue
            }
            if let mutation = try outcome(snapshot, command: command, now: now, protection: protected) {
                result.mutations.append(mutation)
            }
        }
        return result
    }

    /// Direct standalone persistence for clients running without a WAL.
    /// The production archive and lifecycle bridge uses the same preimage
    /// with the enclosing library's WAL instead.
    func commit(_ mutation: DraftMutation) throws {
        guard let draft = mutation.afterRecord ?? mutation.beforeRecord,
              mutation.url == url(libraryID: draft.libraryID, id: draft.id) else {
            throw DraftLifecycleError.unsafePath
        }
        let stateDir = stateDirectory(draft.libraryID)
        _ = try validateDirectories(draft.libraryID)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard try validateDirectories(draft.libraryID) else { throw DraftLifecycleError.unsafePath }
        let lock = Darwin.open(stateDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard lock >= 0 else { throw Self.systemError() }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw Self.systemError() }
        let current = try Self.read(mutation.url)
        if current == mutation.after { return }
        guard current == mutation.before else { throw DraftLifecycleError.conflict }

        if let bytes = mutation.after {
            let staged = stateDir.appendingPathComponent(".draft-stage-\(UUID().uuidString)")
            let fd = Darwin.open(staged.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Self.systemError() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close(); _ = Darwin.unlink(staged.path) }
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            guard Darwin.rename(staged.path, mutation.url.path) == 0 else { throw Self.systemError() }
        } else {
            guard Darwin.unlink(mutation.url.path) == 0 else { throw Self.systemError() }
        }
    }

    private func outcome(_ snapshot: DraftSnapshot, command: DraftCommand, now: Date,
                         protection: Set<DraftProtectionReason>) throws -> DraftMutation? {
        let before = snapshot.record
        let after = try DraftLifecycle.applying(command, to: before, now: now, protection: protection)
        guard after != before else { return nil }
        return .init(url: url(libraryID: before.libraryID, id: before.id), before: snapshot.raw,
                     after: try after.map { try encoder().encode($0) }, beforeRecord: before, afterRecord: after)
    }

    private func stored(in libraryID: UUID) throws -> [DraftSnapshot] {
        guard try validateDirectories(libraryID) else { return [] }
        let names = try FileManager.default.contentsOfDirectory(atPath: stateDirectory(libraryID).path)
        return try names.compactMap { name in
            guard name.hasPrefix("draft-"), name.hasSuffix(".json") else { return nil }
            let key = String(name.dropFirst(6).dropLast(5))
            guard let id = UUID(uuidString: key), name == "draft-\(id.uuidString).json" else {
                throw DraftLifecycleError.unsafePath
            }
            return try snapshot(libraryID: libraryID, id: id)
        }.sorted { $0.record.capturedAt == $1.record.capturedAt
            ? $0.record.id.uuidString < $1.record.id.uuidString : $0.record.capturedAt > $1.record.capturedAt }
    }

    private func decode(_ data: Data, libraryID: UUID, id: UUID) throws -> DraftRecord {
        let decoder = JSONDecoder()
        let record = try decoder.decode(DraftRecord.self, from: data)
        guard record.libraryID == libraryID, record.id == id else { throw DraftLifecycleError.unsafePath }
        try DraftLifecycle.validate(record)
        return record
    }

    private func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private func stateDirectory(_ libraryID: UUID) -> URL {
        directory.appendingPathComponent(libraryID.uuidString, isDirectory: true)
            .appendingPathComponent("state", isDirectory: true)
    }

    private func validateDirectories(_ libraryID: UUID) throws -> Bool {
        let library = directory.appendingPathComponent(libraryID.uuidString, isDirectory: true)
        for location in [directory, library, stateDirectory(libraryID)] {
            var item = stat()
            guard lstat(location.path, &item) == 0 else {
                if errno == ENOENT { return false }
                throw Self.systemError()
            }
            guard item.st_mode & S_IFMT == S_IFDIR else { throw DraftLifecycleError.unsafePath }
        }
        return true
    }

    private static func read(_ location: URL) throws -> Data? {
        let fd = Darwin.open(location.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw systemError()
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var item = stat()
        guard fstat(fd, &item) == 0, item.st_mode & S_IFMT == S_IFREG else {
            throw DraftLifecycleError.unsafePath
        }
        return try handle.readToEnd() ?? Data()
    }

    private static func systemError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}

/// A conservative common scanner over Markdown destinations and bare media
/// references. Names are kept in their original and percent-decoded forms.
enum DraftAttachmentReferences {
    private static let schemes = ["floatnotes://media/", "attachments/"]
    private static let delimiters = CharacterSet(charactersIn: "<>\"'`[]{}")
        .union(.controlCharacters)
    private static let imageOpener = try! NSRegularExpression(pattern: #"\!\[[^\]\r\n]*\]\(\s*"#)

    static func validFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
            && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func inMarkdown(_ markdown: String, conservative: Bool = true) -> Set<String> {
        let text = markdown.replacingOccurrences(of: "\\/", with: "/")
        var names: Set<String> = []
        for prefix in schemes {
            var start = text.startIndex
            while let occurrence = text.range(of: prefix, options: .caseInsensitive,
                                              range: start..<text.endIndex) {
                let index = occurrence.lowerBound
                start = occurrence.upperBound
                guard conservative || isLinkedDestination(in: text, at: index) else { continue }
                let opener = index == text.startIndex ? nil : text[text.index(before: index)]
                let end = destinationEnd(in: text, from: occurrence.upperBound, enclosure: opener)
                let token = String(text[occurrence.upperBound..<end]).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #"\\([()!#?])"#, with: "$1", options: .regularExpression)
                let beforeSuffix = String(token.prefix { $0 != "#" && $0 != "?" })
                if conservative {
                    for raw in [token, beforeSuffix] {
                        let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: ",;!?。；，"))
                        for name in [raw, clean, raw.removingPercentEncoding, clean.removingPercentEncoding]
                            .compactMap({ $0 }) where validFilename(name) { names.insert(name) }
                    }
                } else {
                    let name = beforeSuffix.removingPercentEncoding ?? beforeSuffix
                    if validFilename(name) { names.insert(name) }
                }
            }
        }
        return names
    }

    /// Preserve document order while reusing the established attachment-name rules.
    static func orderedImageNames(in markdown: String) -> [String] {
        var chunks: [(Int, String)] = imageOpener.matches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown)).compactMap { match in
            guard let range = Range(match.range, in: markdown), let end = imageEnd(in: markdown, after: range.upperBound) else { return nil }
            return (match.range.location, String(markdown[range.lowerBound..<end]))
        }
        if let html = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive]) {
            chunks += html.matches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown)).compactMap { match in
                Range(match.range, in: markdown).map { (match.range.location, String(markdown[$0])) }
            }
        }
        var seen: Set<String> = []
        return chunks.sorted { $0.0 < $1.0 }.flatMap { inMarkdown($0.1, conservative: false).sorted() }
            .filter { seen.insert($0).inserted }
    }

    private static func isLinkedDestination(in text: String, at start: String.Index) -> Bool {
        var cursor = start
        if cursor > text.startIndex {
            let slash = text.index(before: cursor)
            if text[slash] == "/", slash > text.startIndex {
                let dot = text.index(before: slash)
                if text[dot] == "." { cursor = dot }
            }
        }
        while cursor > text.startIndex {
            let prior = text.index(before: cursor)
            let c = text[prior]
            if c == "(" || c == ":" {
                return prior > text.startIndex && text[text.index(before: prior)] == "]"
            }
            if c == "<" || c == "\"" || c == "'" { return true }
            if !c.isWhitespace || c.isNewline { return false }
            cursor = prior
        }
        return false
    }

    private static func destinationEnd(in text: String, from start: String.Index, enclosure: Character?) -> String.Index {
        let closer: Character?
        switch enclosure {
        case "<": closer = ">"
        case "\"", "'": closer = enclosure
        default: closer = nil
        }
        var parens = 0
        var escaped = false
        var index = start
        while index < text.endIndex {
            let c = text[index]
            if c.isNewline { break }
            if let closer {
                if c == closer { break }
            } else if escaped {
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "(" {
                parens += 1
            } else if c == ")" {
                if parens == 0 { break }
                parens -= 1
            } else if c.isWhitespace || c.unicodeScalars.contains(where: { delimiters.contains($0) }) {
                break
            }
            text.formIndex(after: &index)
        }
        return index
    }

    static func removingImages(in body: String, filenames: Set<String>) -> String {
        guard !filenames.isEmpty else { return body }
        return replacingImages(in: body) { !inMarkdown($0).isDisjoint(with: filenames) }
    }

    static func portableBody(_ body: String) -> String {
        let images = replacingImages(in: body) { markup in
            guard let opening = markup.range(of: "](") else { return false }
            let target = markup[opening.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " <"))
            return localPath(target)
        }
        // Inline, reference-style and HTML destinations can all carry local screenshot paths.
        let local = #"(?i)(?:file:[^ )<>\r\n\"']*|(?:/[^/]|~/|%2f|[a-z]:[\\/]|\\\\)[^ )<>\r\n\"']*)"#
        let inline = images.replacingOccurrences(
            of: #"(\]\(\s*)<?"# + local + #">?"#, with: "$1#", options: .regularExpression
        )
        let references = inline.replacingOccurrences(
            of: #"(?m)^([ \t]{0,3}\[[^\]\r\n]+\]:\s*)<?"# + local + #">?"#,
            with: "$1#", options: .regularExpression
        )
        let html = references.replacingOccurrences(
            of: #"(\b(?:src|href)\s*=\s*[\"'])"# + local + #"(?:[^\r\n\"']*)"#,
            with: "$1#", options: [.regularExpression, .caseInsensitive]
        )
        return html.replacingOccurrences(of: "floatnotes://media/", with: "attachments/", options: .caseInsensitive)
    }

    private static func localPath(_ target: String) -> Bool {
        let raw = (target.removingPercentEncoding ?? target).lowercased()
        return raw.hasPrefix("file:") || (raw.hasPrefix("/") && !raw.hasPrefix("//")) || raw.hasPrefix("~/")
            || raw.hasPrefix("\\\\") || raw.range(of: #"^[a-z]:[\\/]"#, options: .regularExpression) != nil
    }

    private static func replacingImages(in body: String, predicate: (String) -> Bool) -> String {
        let matches = imageOpener.matches(in: body, range: NSRange(body.startIndex..., in: body))
        let removals: [NSRange] = matches.compactMap { match in
            guard let opener = Range(match.range, in: body), let end = imageEnd(in: body, after: opener.upperBound) else {
                return nil
            }
            let whole = opener.lowerBound..<end
            return predicate(String(body[whole])) ? NSRange(whole, in: body) : nil
        }
        return removals.reversed().reduce(into: body) { result, match in
            if let range = Range(match, in: result) { result.removeSubrange(range) }
        }
    }

    private static func imageEnd(in body: String, after start: String.Index) -> String.Index? {
        var depth = 1
        var enclosure: Character?
        var escaped = false
        var index = start
        while index < body.endIndex {
            let c = body[index]
            if c.isNewline { return nil }
            if escaped {
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if let closer = enclosure {
                if c == closer { enclosure = nil }
            } else {
                switch c {
                case "<": enclosure = ">"
                case "\"": enclosure = c
                case "(": depth += 1
                case ")":
                    depth -= 1
                    if depth == 0 { return body.index(after: index) }
                default: break
                }
            }
            body.formIndex(after: &index)
        }
        return nil
    }
}

enum DraftHandoff {
    /// Render a distinct Markdown section, with relative attachments and precisely
    /// the source fields the user elected to include.
    static func markdown(_ draft: DraftRecord) throws -> String {
        try DraftLifecycle.validate(draft)
        let listedAssets = draft.assets.reduce(into: Set<String>()) { names, asset in names.formUnion(asset.allFilenames) }
        let clean = DraftAttachmentReferences.removingImages(in: draft.body, filenames: listedAssets)
        let body = DraftAttachmentReferences.portableBody(clean).trimmingCharacters(in: .whitespacesAndNewlines)
        var sections = ["## \(line(draft.title))"]
        if !body.isEmpty { sections.append(body) }

        var occupied: Set<Int> = []
        var figures: [String] = []
        for asset in draft.assets {
            guard let name = asset.selectedFilename, let link = attachmentLink(name) else {
                throw DraftLifecycleError.invalidContent
            }
            let preferred = asset.figureNumber ?? 1
            let number = (preferred...).first(where: { !occupied.contains($0) }) ?? preferred
            occupied.insert(number)
            let caption = asset.caption.flatMap(safeLabel)
            let label = "图 \(number)" + (caption.map { " · \($0)" } ?? "")
            figures.append("- \(label)")
            sections.append("### \(label)\n\n![图 \(number)](\(link))")
        }

        var provenance: [String] = []
        if draft.source.includeCapturedAt, draft.capturedAt != .distantPast {
            provenance.append("- 采集时间（UTC）：\(ISO8601DateFormatter().string(from: draft.capturedAt))")
        }
        if draft.source.includeApp, let app = draft.source.appName.flatMap(safeLabel) {
            provenance.append("- 来源应用：\(app)")
        }
        if draft.source.includeURL, let address = draft.source.url.flatMap(safeURL) {
            provenance.append("- 来源网页：<\(address)>")
        }
        if draft.isAIGenerated { provenance.append("- 标识：AI 辅助生成") }
        let labels = draft.aiLabels.compactMap(safeLabel)
        if !labels.isEmpty { provenance.append("- 辅助标签：\(labels.joined(separator: "、"))") }
        provenance.append(contentsOf: figures)
        if !provenance.isEmpty {
            sections.append("### 来源\n\n\(provenance.joined(separator: "\n"))")
        }
        return sections.joined(separator: "\n\n") + "\n"
    }

    static func attachmentLink(_ name: String) -> String? {
        guard DraftAttachmentReferences.validFilename(name) else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_~")
        return name.addingPercentEncoding(withAllowedCharacters: allowed).map { "attachments/\($0)" }
    }

    private static func safeURL(_ text: String) -> String? {
        guard let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host,
              !host.isEmpty, url.user == nil, url.password == nil, let value = url.url?.absoluteString,
              value.rangeOfCharacter(from: CharacterSet(charactersIn: "<>\r\n")) == nil else { return nil }
        return value
    }

    private static func safeLabel(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("\\"),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              !trimmed.lowercased().hasPrefix("file:") else { return nil }
        return line(trimmed)
    }

    private static func line(_ string: String) -> String {
        let escaped = Set<Character>(["\\", "`", "*", "_", "[", "]", "<", ">", "#", "!", "|"])
        return string.reduce(into: "") { result, character in
            if escaped.contains(character) { result.append("\\") }
            result.append(character)
        }
    }
}
