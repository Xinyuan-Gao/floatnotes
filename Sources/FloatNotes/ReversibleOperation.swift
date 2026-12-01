import CryptoKit
import Darwin
import Foundation

/// One confirmed local change. Markdown stays portable and retains no transaction markers.
struct ReversibleOperation: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case insertAI, replaceAI, createDraft, archive, archiveAI, merge, trash, draftState, saveTeleprompter, restoreDraft
        case dropToNote

        var isAI: Bool {
            switch self {
            case .insertAI, .replaceAI, .createDraft, .saveTeleprompter, .archiveAI: return true
            default: return false
            }
        }
    }

    enum Target: Codable, Hashable, Sendable {
        case note(String)
        case attachment(String)
        case state(String)

        var name: String {
            switch self {
            case .note(let value), .attachment(let value), .state(let value): return value
            }
        }

        var isAttachment: Bool {
            if case .attachment = self { return true }
            return false
        }
    }

    struct FileVersion: Codable, Equatable, Sendable {
        let sha256: String
        let device: Int32
        let inode: UInt64
        let birthSeconds: Int
        let birthNanoseconds: Int
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let mode: UInt16
    }

    struct Snapshot: Codable, Equatable, Sendable {
        let data: Data?
        let version: FileVersion?
    }

    /// This identifier belongs to the persisted edit, independent of transient editor block IDs.
    /// The offset locates the reviewed text. Undo also checks the bytes and adjacent anchors.
    struct BlockChange: Codable, Equatable, Sendable {
        let blockID: String
        let afterOffset: Int
        let before: Data
        let after: Data
    }

    struct Change: Codable, Sendable {
        let target: Target
        let before: Data?
        let after: Data?
        let blockChanges: [BlockChange]?
        let expectedVersion: FileVersion?

        init(target: Target, before: Data?, after: Data?, blockChanges: [BlockChange]? = nil,
             expectedVersion: FileVersion? = nil) {
            self.target = target
            self.before = before
            self.after = after
            self.blockChanges = blockChanges
            self.expectedVersion = expectedVersion
        }
    }

    let operationID: UUID
    let libraryID: UUID
    let kind: Kind
    let title: String
    let changes: [Change]
    let attachmentReferences: Set<String>
    let date: Date

    init(operationID: UUID = UUID(), libraryID: UUID, kind: Kind, title: String,
         changes: [Change], attachmentReferences: Set<String> = [], date: Date = Date()) {
        self.operationID = operationID
        self.libraryID = libraryID
        self.kind = kind
        self.title = title
        self.changes = changes
        self.attachmentReferences = attachmentReferences
        self.date = date
    }
}

/// Replays a per-library, write-ahead journal. Operations are serialized across instances and processes.
final class ReversibleOperationStore {
    typealias Target = ReversibleOperation.Target
    typealias Snapshot = ReversibleOperation.Snapshot
    typealias FileVersion = ReversibleOperation.FileVersion
    typealias PreserveIdentity = (URL, URL, () throws -> Void) throws -> Void

    enum Status: String, Codable, Sendable {
        case prepared, committed, undoPrepared, undone, rolledBack, resolved

        var needsRecovery: Bool { self == .prepared || self == .undoPrepared }
    }

    enum Checkpoint: Equatable, Sendable {
        case journalPrepared
        case stagePrepared(Int)
        case allStagesPrepared
        case willPublish(Int)
        case didPublish(Int)
        case willMarkTerminal
        case terminalMarked
    }

    enum StoreError: LocalizedError {
        case wrongLibrary
        case invalidTarget(String)
        case unsupportedMetadata
        case fileChanged(String)
        case invalidBlock(String)
        case unexpectedOperationID
        case operationNotFound
        case historyCleared
        case recoveryRequired
        case interrupted(Checkpoint)

        var errorDescription: String? {
            switch self {
            case .wrongLibrary: return L10n.text("笔记库已更换，原操作仍归属其原库。")
            case .invalidTarget(let name): return L10n.text("无法安全读取或写入「\(name)」。")
            case .unsupportedMetadata: return L10n.text("无法读取此次变更的记录，原文件已保留。")
            case .fileChanged(let name): return L10n.text("「\(name)」已有其他修改，已暂停写入。")
            case .invalidBlock(let name): return L10n.text("「\(name)」的内容位置已变化，请重新核对。")
            case .unexpectedOperationID: return L10n.text("此操作编号已关联到另一项变更。")
            case .operationNotFound: return L10n.text("找不到此操作。")
            case .historyCleared: return L10n.text("此操作的撤销数据已清理。")
            case .recoveryRequired: return L10n.text("上一次变更尚待恢复。请查看差异或恢复为副本。")
            case .interrupted: return L10n.text("操作中断，重开时会先核对恢复记录。")
            }
        }
    }

    struct RecoveryCopy {
        let target: Target
        let suggestedName: String
        let original: Data?
        let current: Data?
        let proposed: Data?
        let displaced: Data?
    }

    struct Record: Codable, Sendable {
        let operation: ReversibleOperation
        fileprivate let requestDigest: String
        fileprivate let rootVersion: DirectoryVersion
        fileprivate(set) var status: Status
        fileprivate(set) var updatedAt: Date
        fileprivate var steps: [Step]
        fileprivate var staged = false
        fileprivate var undoing = false
        fileprivate var rollingBack = false
        fileprivate var installed: [Installation] = []
        fileprivate var resolvedArtifacts: [RecoveryArtifact] = []

        var operationID: UUID { operation.operationID }
        var createdAt: Date { operation.date }
        var title: String { operation.title }
        var affectedTargets: [Target] { operation.changes.map(\.target) }
        var isAI: Bool { operation.kind.isAI }
    }

    fileprivate struct DirectoryVersion: Codable, Equatable, Sendable {
        let path: String
        let device: Int32
        let inode: UInt64
        let birthSeconds: Int
        let birthNanoseconds: Int
    }

    fileprivate struct RecoveryArtifact: Codable, Sendable {
        let target: Target
        let staged: Snapshot
    }

    fileprivate struct Installation: Codable, Sendable {
        let target: Target
        let version: FileVersion
        let noteID: UUID?
    }

    fileprivate struct Step: Codable, Sendable {
        let target: Target
        let before: Snapshot
        let after: Data?
        var stagedVersion: FileVersion?
    }

    private enum JournalStamp: Equatable {
        case absent
        case directory(device: Int32, inode: UInt64, modifiedSeconds: Int, modifiedNanoseconds: Int)
    }

    private struct Tombstone: Codable {
        let operation: ReversibleOperation
        let requestDigest: String
        let rootVersion: DirectoryVersion
        let status: Status
        let updatedAt: Date

        var record: Record {
            .init(operation: operation, requestDigest: requestDigest, rootVersion: rootVersion,
                  status: status, updatedAt: updatedAt, steps: [])
        }
    }

    private struct Journal: Codable {
        let format: Int
        let record: Record
    }

    private struct DigestInput: Codable {
        struct Difference: Codable {
            let target: Target
            let before: Data?
            let after: Data?
        }
        let kind: ReversibleOperation.Kind
        let differences: [Difference]
        let attachmentReferences: [String]
    }

    let libraryID: UUID
    let root: URL
    let privateDirectory: URL
    private let fault: ((Checkpoint) throws -> Void)?
    private let preserveNoteIdentity: PreserveIdentity?
    private let noteIdentity: ((String) -> UUID?)?
    private let reconcilePublishedNote: ((URL, URL) throws -> Void)?
    private let attachmentReferencesInMarkdown: ((String) -> Set<String>)?
    private var recoveredJournalStamp: JournalStamp?
    private let initialRootVersion: DirectoryVersion?

    init(libraryID: UUID, root: URL, privateDirectory: URL = ReversibleOperationStore.privateDirectory(),
         fault: ((Checkpoint) throws -> Void)? = nil, preserveNoteIdentity: PreserveIdentity? = nil,
         noteIdentity: ((String) -> UUID?)? = nil,
         reconcilePublishedNote: ((URL, URL) throws -> Void)? = nil,
         attachmentReferencesInMarkdown: ((String) -> Set<String>)? = nil) {
        self.libraryID = libraryID
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        self.privateDirectory = privateDirectory.resolvingSymlinksInPath().standardizedFileURL
        self.fault = fault
        self.preserveNoteIdentity = preserveNoteIdentity
        self.noteIdentity = noteIdentity
        self.reconcilePublishedNote = reconcilePublishedNote
        self.attachmentReferencesInMarkdown = attachmentReferencesInMarkdown
        initialRootVersion = try? Self.directoryVersion(self.root)
    }

    static func privateDirectory() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let path = env["FLOATNOTES_REVERSIBLE_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        // Existing isolated fixtures already pin this directory.
        if let path = env["FLOATNOTES_APPEARANCE_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("reversible", isDirectory: true)
        }
        let bundle = Bundle.main.bundleIdentifier ?? "com.xy.floatnotes.cli"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundle, isDirectory: true).appendingPathComponent("reversible", isDirectory: true)
    }

    static func stateDirectory(privateDirectory: URL, libraryID: UUID) -> URL {
        privateDirectory.appendingPathComponent(libraryID.uuidString, isDirectory: true)
            .appendingPathComponent("state", isDirectory: true)
    }

    func stateURL(_ name: String) -> URL {
        Self.stateDirectory(privateDirectory: privateDirectory, libraryID: libraryID).appendingPathComponent(name)
    }

    private var libraryDirectory: URL { privateDirectory.appendingPathComponent(libraryID.uuidString, isDirectory: true) }
    private var historyDirectory: URL { libraryDirectory.appendingPathComponent("journal", isDirectory: true) }
    private var tombstonesURL: URL { libraryDirectory.appendingPathComponent("cleared-history.json") }

    // MARK: - Versioned file reads and public commands

    func snapshot(_ target: Target) throws -> Snapshot { try Self.snapshot(at: endpoint(target)) }

    static func snapshot(at url: URL) throws -> Snapshot {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return Snapshot(data: nil, version: nil) }
            throw Self.posixError(url)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw Self.posixError(url) }
        guard before.st_mode & S_IFMT == S_IFREG else { throw StoreError.invalidTarget(url.lastPathComponent) }
        let data = try handle.readToEnd() ?? Data()
        let digest = Self.hash(data)
        var after = stat()
        var named = stat()
        guard fstat(fd, &after) == 0, lstat(url.path, &named) == 0,
              before.st_size == data.count, after.st_size == before.st_size,
              Self.version(before, digest: digest) == Self.version(after, digest: digest),
              Self.version(named, digest: digest) == Self.version(after, digest: digest)
        else { throw StoreError.fileChanged(url.lastPathComponent) }
        return Snapshot(data: data, version: Self.version(after, digest: digest))
    }

    /// Compare and publish a regular editor save using the same optimistic boundary as WAL.
    /// If a third party writes inside the final rename race, a displaced version is retained
    /// in the destination folder when it cannot safely be returned to its original path.
    static func publish(data: Data?, to destination: URL, expecting before: Snapshot,
                        preserveIdentity: PreserveIdentity? = nil) throws {
        let current = try snapshot(at: destination)
        guard current == before else { throw StoreError.fileChanged(destination.lastPathComponent) }
        guard before.data != data else { return }
        try validateWritable(destination, before: before)
        let stage = destination.deletingLastPathComponent()
            .appendingPathComponent(".floatnotes-save-\(UUID().uuidString).tmp")
        if let data { try writeExclusive(data, to: stage, mode: fileMode(before)) }
        defer {
            if let leftover = try? snapshot(at: stage), leftover.data == before.data || leftover.data == data {
                try? FileManager.default.removeItem(at: stage)
            }
        }
        let staged = try snapshot(at: stage)
        try exchange(destination, stagedAt: stage, before: before, after: staged, preserveIdentity: preserveIdentity)
    }

    @discardableResult
    func commit(_ input: ReversibleOperation) throws -> Record {
        guard input.libraryID == libraryID else { throw StoreError.wrongLibrary }
        return try withLibraryLock(create: true) {
            let rootVersion = try verifyRoot()
            let digest = try requestDigest(input)
            if let known = try loadRecord(input.operationID) ?? loadTombstones()[input.operationID.uuidString]?.record {
                guard known.requestDigest == digest else { throw StoreError.unexpectedOperationID }
                try check(known)
                if known.status.needsRecovery { try recoverUnlocked() }
                return try loadRecord(input.operationID) ?? known
            }
            try recoverUnlocked()
            var ordered = input.changes.filter(\.target.isAttachment)
            ordered += input.changes.filter { !$0.target.isAttachment }
            guard Set(ordered.map(\.target)).count == ordered.count else { throw StoreError.unsupportedMetadata }
            var clean: [ReversibleOperation.Change] = []
            var steps: [Step] = []
            for change in ordered {
                let found = try snapshot(change.target)
                let confirmed = change.expectedVersion ?? (found.data == change.before ? found.version : nil)
                let hunks: [ReversibleOperation.BlockChange]?
                if case .note = change.target, let before = change.before, let after = change.after {
                    hunks = try Self.makeHunks(change.blockChanges, from: before, to: after, title: change.target.name)
                } else {
                    hunks = nil
                }
                clean.append(.init(target: change.target, before: change.before, after: change.after,
                                   blockChanges: hunks, expectedVersion: confirmed))
                let base = Snapshot(data: change.before, version: confirmed)
                steps.append(Step(target: change.target, before: base, after: change.after))
            }
            let storedOperation = ReversibleOperation(operationID: input.operationID, libraryID: libraryID,
                kind: input.kind, title: input.title, changes: clean, attachmentReferences: input.attachmentReferences, date: input.date)
            var record = Record(operation: storedOperation, requestDigest: digest, rootVersion: rootVersion,
                                status: .prepared, updatedAt: Date(), steps: steps)
            // Validate all caller read versions, including no-op targets, before publishing a prepared record.
            // Write conflict records too so the user can recover an explicit alternative.
            try write(record)
            for step in steps {
                if try snapshot(step.target) != step.before {
                    record.status = .rolledBack
                    record.steps = []
                    record.updatedAt = Date()
                    try write(record)
                    throw StoreError.fileChanged(step.target.name)
                }
            }
            try hit(.journalPrepared)
            return try perform(&record)
        }
    }

    @discardableResult
    func undo(_ operationID: UUID) throws -> Record {
        try withLibraryLock(create: false) {
            try recoverUnlocked()
            if try loadTombstones()[operationID.uuidString] != nil { throw StoreError.historyCleared }
            guard var record = try loadRecord(operationID) else { throw StoreError.operationNotFound }
            try check(record)
            if record.status == .undone { return record }
            guard record.status == .committed else { throw StoreError.recoveryRequired }
            var inverse: [Step] = []
            // Undo source restoration before detaching destination references.
            for change in record.operation.changes.reversed() {
                if change.before == change.after { continue }
                if change.target.isAttachment {
                    // Never unlink an asset during Undo. The shared reference scan decides when to collect it.
                    continue
                }
                let current = try snapshot(change.target)
                if current.data == change.before { continue }
                if case .note(let name) = change.target,
                   let installed = record.installed.first(where: { $0.target == change.target }),
                   !Self.samePhysicalFile(current.version, installed.version) {
                    guard let known = installed.noteID, noteIdentity?(name) == known else {
                        throw StoreError.fileChanged(name)
                    }
                }
                let restored: Data?
                if case .note = change.target, let current = current.data, let after = change.after,
                   let before = change.before, current != after {
                    restored = try Self.localizedInverse(current: current, reviewed: after, before: before,
                                                         hunks: change.blockChanges ?? [], name: change.target.name)
                } else {
                    guard current.data == change.after else { throw StoreError.fileChanged(change.target.name) }
                    restored = change.before
                }
                inverse.append(.init(target: change.target, before: current, after: restored))
            }
            // Previewed changes must all plan cleanly before any undo step can publish.
            record.steps = inverse.filter { $0.before.data != $0.after }
            record.status = .undoPrepared
            record.undoing = true
            record.rollingBack = false
            record.staged = false
            record.updatedAt = Date()
            try write(record)
            try hit(.journalPrepared)
            return try perform(&record)
        }
    }

    func recover() throws {
        try withLibraryLock(create: false) { try recoverUnlocked() }
    }

    func history(target: Target? = nil) throws -> [Record] {
        try withLibraryLock(create: false) {
            let cleared = try loadTombstones()
            let all = try records()
            for record in all { try check(record) }
            return all.filter { record in
                cleared[record.operationID.uuidString] == nil
                    && (target.map(record.affectedTargets.contains) ?? true)
            }.sorted { $0.createdAt > $1.createdAt }
        }
    }

    func clearCommittedHistory() throws {
        try withLibraryLock(create: false) {
            let all = try records()
            guard !all.contains(where: { $0.status.needsRecovery }) else { throw StoreError.recoveryRequired }
            guard !all.isEmpty else { return }
            var cleared = try loadTombstones()
            for var record in all {
                try check(record)
                try cleanStages(for: &record)
                let reduced = ReversibleOperation(operationID: record.operationID, libraryID: libraryID,
                    kind: record.operation.kind, title: record.title, changes: [], date: record.createdAt)
                cleared[record.operationID.uuidString] = Tombstone(operation: reduced, requestDigest: record.requestDigest,
                    rootVersion: record.rootVersion, status: record.status, updatedAt: record.updatedAt)
            }
            try Self.writeAtomic(try Self.encoder().encode(cleared), to: tombstonesURL)
            for record in all {
                try FileManager.default.removeItem(at: journalURL(record.operationID))
            }
            try Self.syncDirectory(historyDirectory)
        }
    }

    func protectedAttachmentNames() throws -> Set<String> {
        try withLibraryLock(create: false) {
            let cleared = try loadTombstones()
            var names: Set<String> = []
            for record in try records() where cleared[record.operationID.uuidString] == nil {
                try check(record)
                names.formUnion(record.operation.attachmentReferences)
                for change in record.operation.changes {
                    if case .attachment(let name) = change.target { names.insert(name) }
                    // Callers normally provide explicit unified references. Keep the WAL conservative
                    // even for version-one records produced by other app entry points.
                    names.formUnion(attachmentNames(in: change.before))
                    names.formUnion(attachmentNames(in: change.after))
                }
                for step in record.steps {
                    names.formUnion(attachmentNames(in: step.before.data))
                    names.formUnion(attachmentNames(in: step.after))
                }
                for artifact in record.resolvedArtifacts {
                    if case .attachment(let name) = artifact.target { names.insert(name) }
                    names.formUnion(attachmentNames(in: artifact.staged.data))
                }
            }
            return names
        }
    }

    func recoveryCopies(for operationID: UUID) throws -> [RecoveryCopy] {
        try withLibraryLock(create: false) {
            guard let record = try loadRecord(operationID) else { throw StoreError.operationNotFound }
            try check(record)
            return record.operation.changes.compactMap { change in
                guard !change.target.isAttachment else { return nil }
                let displaced = record.resolvedArtifacts.first { $0.target == change.target }?.staged.data
                    ?? record.steps.firstIndex { $0.target == change.target }.flatMap { index -> Data? in
                    let path = try? stagingURL(for: record, at: index)
                    let bytes = path.flatMap { try? Self.snapshot(at: $0).data }
                    return bytes == change.before || bytes == change.after ? nil : bytes
                }
                return RecoveryCopy(target: change.target, suggestedName: change.target.name + " 恢复副本",
                    original: change.before, current: try? snapshot(change.target).data,
                    proposed: change.after, displaced: displaced)
            }
        }
    }

    /// Called only after the user independently confirms keeping the current files.
    /// A read-only/replaced endpoint may make automatic rollback unsafe. Persist
    /// all still-displaced file bytes before ending that operation's write block.
    @discardableResult
    func keepCurrentAfterConflict(_ operationID: UUID) throws -> Record {
        try withLibraryLock(create: false) {
            guard let record = try loadRecord(operationID) else { throw StoreError.operationNotFound }
            try check(record)
            if record.status == .resolved {
                var cleanup = record
                try? cleanStages(for: &cleanup)
                return cleanup
            }
            guard record.status.needsRecovery, record.rollingBack, record.staged else {
                throw StoreError.recoveryRequired
            }
            var terminal = record
            var blocked = false
            for index in record.steps.indices {
                let step = record.steps[index]
                guard step.before.data != step.after else { continue }
                let stage = try Self.snapshot(at: stagingURL(for: record, at: index))
                let expected = Snapshot(data: step.after, version: step.stagedVersion)
                if stage.data != nil {
                    terminal.resolvedArtifacts.append(.init(target: step.target, staged: stage))
                }
                do {
                    if try state(record, at: index) == .applied {
                        try Self.validateWritable(try endpoint(step.target), before: expected)
                    }
                } catch {
                    if stage != expected { blocked = true }
                }
            }
            guard blocked else { throw StoreError.recoveryRequired }
            terminal.status = .resolved
            terminal.updatedAt = Date()
            try write(terminal)
            // Resolution only publishes private metadata. Leave any still-changing
            // temporary file in place and never write a destination here.
            try? cleanStages(for: &terminal)
            return terminal
        }
    }

    // MARK: - WAL publication, replay and rollback

    private enum StepState {
        case pending, applied
    }

    private func perform(_ record: inout Record) throws -> Record {
        do {
            try check(record)
            if record.rollingBack {
                try rollback(&record)
                return record
            }
            if !record.staged {
                // All staging succeeds before the first library mutation.
                for index in record.steps.indices {
                    let step = record.steps[index]
                    let url = try endpoint(step.target, createParent: true)
                    let stage = try stagingURL(for: record, at: index)
                    guard try Self.snapshot(at: url) == step.before else { throw StoreError.fileChanged(step.target.name) }
                    if step.before.data == step.after { continue }
                    try Self.validateWritable(url, before: step.before)
                    if let data = step.after {
                        if try Self.snapshot(at: stage).data == nil {
                            try Self.writeExclusive(data, to: stage, mode: Self.fileMode(step.before))
                        }
                        let staged = try Self.snapshot(at: stage)
                        guard staged.data == data else { throw StoreError.fileChanged(step.target.name) }
                        record.steps[index].stagedVersion = staged.version
                    }
                    try hit(.stagePrepared(index))
                }
                record.staged = true
                try write(record)
                try hit(.allStagesPrepared)
            }
            let disposition = try record.steps.indices.map { try state(record, at: $0) }
            for index in record.steps.indices where disposition[index] == .applied {
                try reconcileNote(for: record, at: index)
            }
            for index in record.steps.indices where disposition[index] == .pending {
                try check(record)
                try hit(.willPublish(index))
                let step = record.steps[index]
                let incoming = Snapshot(data: step.after, version: step.stagedVersion)
                try Self.exchange(try endpoint(step.target), stagedAt: try stagingURL(for: record, at: index),
                                  before: step.before, after: incoming, preserveIdentity: identityHook(for: step.target))
                try hit(.didPublish(index))
            }
            // A later writer may have changed an earlier endpoint during this batch.
            // If so, retain both versions and recover the other verified steps.
            for index in record.steps.indices {
                guard try state(record, at: index) == .applied else {
                    throw StoreError.fileChanged(record.steps[index].target.name)
                }
            }
            try hit(.willMarkTerminal)
            var committed = record
            if !record.undoing {
                committed.installed = record.steps.compactMap { step in
                    guard case .note(let name) = step.target, let version = step.stagedVersion else { return nil }
                    return Installation(target: step.target, version: version, noteID: noteIdentity?(name))
                }
            }
            committed.status = record.undoing ? .undone : .committed
            committed.updatedAt = Date()
            try write(committed)
            record = committed
            try hit(.terminalMarked)
            try? cleanStages(for: &record)
            return record
        } catch StoreError.interrupted(let point) {
            throw StoreError.interrupted(point)
        } catch {
            // Terminal cleanup can safely retry after relaunch. Never reverse a committed change.
            if record.status.needsRecovery {
                record.rollingBack = true
                // Persist rollback intent before modifying any published targets.
                try write(record)
                try rollback(&record)
            }
            throw error
        }
    }

    private func state(_ record: Record, at index: Int) throws -> StepState {
        let step = record.steps[index]
        let current = try snapshot(step.target)
        let staged = try Self.snapshot(at: stagingURL(for: record, at: index))
        let reviewedAfter = Snapshot(data: step.after, version: step.stagedVersion)
        if step.before.data == step.after {
            guard current == step.before, staged.data == nil else { throw StoreError.fileChanged(step.target.name) }
            return .applied
        }
        if current == step.before && staged == reviewedAfter { return .pending }
        if current == reviewedAfter && staged == step.before { return .applied }
        throw StoreError.fileChanged(step.target.name)
    }

    private func rollback(_ record: inout Record) throws {
        var blocked = false
        if record.staged {
            for index in record.steps.indices.reversed() {
                let step = record.steps[index]
                let stage = try stagingURL(for: record, at: index)
                let after = Snapshot(data: step.after, version: step.stagedVersion)
                guard step.before.data != step.after else { continue }
                do {
                    if try state(record, at: index) == .applied {
                        try reconcileNote(for: record, at: index)
                        try Self.exchange(try endpoint(step.target), stagedAt: stage, before: after,
                                          after: step.before, preserveIdentity: identityHook(for: step.target))
                    }
                } catch {
                    // The staged afterimage still being present means this step never published,
                    // or was already rolled back. Preserve the external destination in place.
                    if (try? Self.snapshot(at: stage)) != after { blocked = true }
                }
            }
        }
        guard !blocked else { throw StoreError.recoveryRequired }
        var terminal = record
        terminal.status = record.undoing ? .committed : .rolledBack
        terminal.updatedAt = Date()
        try write(terminal)
        record = terminal
        try? cleanStages(for: &record)
    }

    private func cleanStages(for record: inout Record) throws {
        guard !record.steps.isEmpty else { return }
        for index in record.steps.indices {
            let step = record.steps[index]
            let stage = try stagingURL(for: record, at: index)
            let current = try Self.snapshot(at: stage)
            let captured = record.resolvedArtifacts.first { $0.target == step.target }?.staged
            if current.data != nil, current == step.before || current.data == step.after || current == captured {
                try FileManager.default.removeItem(at: stage)
                try Self.syncDirectory(stage.deletingLastPathComponent())
            }
        }
        record.steps = []
        record.staged = false
        record.rollingBack = false
        record.undoing = false
        try write(record)
    }

    private func recoverUnlocked() throws {
        _ = try verifyRoot()
        // All journal updates replace a private file atomically. When the directory
        // has not changed, frequent debounced editor writes need only the status check.
        let stamp = try journalStamp()
        if recoveredJournalStamp == stamp { return }
        let cleared = try loadTombstones()
        for var record in try records().sorted(by: { $0.createdAt < $1.createdAt }) {
            guard cleared[record.operationID.uuidString] == nil else { continue }
            try check(record)
            if record.status.needsRecovery { _ = try perform(&record) }
            else { try? cleanStages(for: &record) }
        }
        recoveredJournalStamp = try journalStamp()
    }

    private func journalStamp() throws -> JournalStamp {
        var info = stat()
        if lstat(historyDirectory.path, &info) != 0 {
            if errno == ENOENT { return .absent }
            throw Self.posixError(historyDirectory)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw StoreError.unsupportedMetadata }
        return .directory(device: info.st_dev, inode: info.st_ino, modifiedSeconds: info.st_mtimespec.tv_sec,
                          modifiedNanoseconds: info.st_mtimespec.tv_nsec)
    }

    private func reconcileNote(for record: Record, at index: Int) throws {
        let step = record.steps[index]
        guard let reconcilePublishedNote, case .note = step.target, step.before.data != nil,
              step.after != nil, step.before.data != step.after else { return }
        try reconcilePublishedNote(try endpoint(step.target), try stagingURL(for: record, at: index))
    }

    private func identityHook(for target: Target) -> PreserveIdentity? {
        if case .note = target { return preserveNoteIdentity }
        return nil
    }

    private func hit(_ checkpoint: Checkpoint) throws {
        do { try fault?(checkpoint) }
        catch { throw StoreError.interrupted(checkpoint) }
    }

    // MARK: - Atomic file operations and journal persistence

    private static func exchange(_ destination: URL, stagedAt stage: URL, before: Snapshot, after: Snapshot,
                                 preserveIdentity: PreserveIdentity?) throws {
        let perform = {
            guard try snapshot(at: destination) == before,
                  try snapshot(at: stage) == after else { throw StoreError.fileChanged(destination.lastPathComponent) }
            try validateWritable(destination, before: before)

            if before.data == nil {
                try rename(stage, to: destination, flags: UInt32(RENAME_EXCL))
                if try snapshot(at: destination) != after {
                    throw StoreError.fileChanged(destination.lastPathComponent)
                }
            } else if after.data == nil {
                try rename(destination, to: stage, flags: UInt32(RENAME_EXCL))
                if try snapshot(at: stage) != before {
                    // The destination became a new file only after our precondition check.
                    // Restore the displaced bytes if the name is free, otherwise retain the stage.
                    try? rename(stage, to: destination, flags: UInt32(RENAME_EXCL))
                    throw StoreError.fileChanged(destination.lastPathComponent)
                }
            } else {
                try rename(stage, to: destination, flags: UInt32(RENAME_SWAP))
                let displaced = try snapshot(at: stage)
                let installed = try snapshot(at: destination)
                if displaced != before {
                    // Atomic exchange preserves the file we actually displaced. Avoid replacing
                    // a later third-party version when trying to put it back.
                    if installed == after {
                        try? rename(stage, to: destination, flags: UInt32(RENAME_SWAP))
                    }
                    throw StoreError.fileChanged(destination.lastPathComponent)
                }
                guard installed == after else { throw StoreError.fileChanged(destination.lastPathComponent) }
            }
            try syncDirectory(destination.deletingLastPathComponent())
        }
        if let preserveIdentity, before.data != nil, after.data != nil {
            try preserveIdentity(destination, stage, perform)
        } else {
            try perform()
        }
    }

    private static func validateWritable(_ url: URL, before: Snapshot) throws {
        let parent = url.deletingLastPathComponent()
        var info = stat()
        guard lstat(parent.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw StoreError.invalidTarget(url.lastPathComponent)
        }
        guard info.st_mode & 0o222 != 0, access(parent.path, W_OK | X_OK) == 0,
              (before.version?.mode ?? 0o600) & 0o222 != 0,
              before.data == nil || access(url.path, W_OK) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES), userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    private static func rename(_ source: URL, to destination: URL, flags: UInt32) throws {
        guard renamex_np(source.path, destination.path, flags) == 0 else { throw posixError(destination) }
    }

    private static func writeExclusive(_ data: Data, to url: URL, mode: mode_t) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw posixError(url) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw posixError(url) }
            try handle.close()
            try syncDirectory(url.deletingLastPathComponent())
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func writeAtomic(_ data: Data, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".journal-\(UUID().uuidString).tmp")
        try writeExclusive(data, to: stage, mode: 0o600)
        defer { try? FileManager.default.removeItem(at: stage) }
        try rename(stage, to: url, flags: 0)
        try syncDirectory(parent)
    }

    private static func syncDirectory(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw posixError(url) }
        defer { Darwin.close(fd) }
        if fsync(fd) != 0, errno != EINVAL, errno != ENOTSUP { throw posixError(url) }
    }

    private func endpoint(_ target: Target, createParent: Bool = false) throws -> URL {
        let name = target.name
        let badCharacters = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        guard !name.isEmpty, !name.hasPrefix("."), name.rangeOfCharacter(from: badCharacters) == nil else {
            throw StoreError.invalidTarget(name)
        }
        _ = try verifyRoot()
        switch target {
        case .note: return root.appendingPathComponent(name).appendingPathExtension("md")
        case .attachment:
            let directory = root.appendingPathComponent("attachments", isDirectory: true)
            if createParent {
                try Self.ensureDirectory(directory, intermediate: false, mode: 0o755)
            } else {
                _ = try Self.isDirectory(directory)
            }
            return directory.appendingPathComponent(name)
        case .state:
            let directory = Self.stateDirectory(privateDirectory: privateDirectory, libraryID: libraryID)
            if createParent {
                try Self.ensureDirectory(directory, intermediate: false, mode: 0o700)
            } else {
                _ = try Self.isDirectory(directory)
            }
            return directory.appendingPathComponent(name)
        }
    }

    private func stagingURL(for record: Record, at index: Int) throws -> URL {
        let direction = record.undoing ? "undo" : "forward"
        let name = ".floatnotes-wal-\(record.operationID.uuidString)-\(direction)-\(index).tmp"
        return try endpoint(record.steps[index].target).deletingLastPathComponent().appendingPathComponent(name)
    }

    private func withLibraryLock<T>(create: Bool, _ body: () throws -> T) throws -> T {
        if create {
            try Self.ensureDirectory(privateDirectory, intermediate: true, mode: 0o700)
            try Self.ensureDirectory(libraryDirectory, intermediate: false, mode: 0o700)
            try Self.ensureDirectory(historyDirectory, intermediate: false, mode: 0o700)
        } else {
            guard try Self.isDirectory(privateDirectory), try Self.isDirectory(libraryDirectory) else { return try body() }
            _ = try Self.isDirectory(historyDirectory)
        }
        let lockURL = libraryDirectory.appendingPathComponent(".transaction.lock")
        let flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC | (create ? O_CREAT : 0)
        let fd = Darwin.open(lockURL.path, flags, mode_t(0o600))
        guard fd >= 0 else {
            if !create, errno == ENOENT { return try body() }
            throw Self.posixError(lockURL)
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw StoreError.unsupportedMetadata }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw Self.posixError(lockURL) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func records() throws -> [Record] {
        guard try Self.isDirectory(historyDirectory) else { return [] }
        let names = try FileManager.default.contentsOfDirectory(at: historyDirectory, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])
        return try names.compactMap { url in
            guard url.pathExtension == "json",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            return try loadRecord(id)
        }
    }

    private func loadRecord(_ id: UUID) throws -> Record? {
        let url = journalURL(id)
        guard let data = try Self.snapshot(at: url).data else { return nil }
        let envelope = try JSONDecoder().decode(Journal.self, from: data)
        guard envelope.format == 1, envelope.record.operationID == id else { throw StoreError.unsupportedMetadata }
        return envelope.record
    }

    private func loadTombstones() throws -> [String: Tombstone] {
        guard let bytes = try Self.snapshot(at: tombstonesURL).data else { return [:] }
        return try JSONDecoder().decode([String: Tombstone].self, from: bytes)
    }

    private func write(_ record: Record) throws {
        recoveredJournalStamp = nil
        try Self.writeAtomic(try Self.encoder().encode(Journal(format: 1, record: record)), to: journalURL(record.operationID))
    }

    private func journalURL(_ id: UUID) -> URL {
        historyDirectory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private func check(_ record: Record) throws {
        guard record.operation.libraryID == libraryID,
              try verifyRoot() == record.rootVersion else { throw StoreError.wrongLibrary }
    }

    private func verifyRoot() throws -> DirectoryVersion {
        let version = try Self.directoryVersion(root)
        guard version == initialRootVersion else { throw StoreError.wrongLibrary }
        return version
    }

    private func requestDigest(_ operation: ReversibleOperation) throws -> String {
        let input = DigestInput(kind: operation.kind, differences: operation.changes.map {
            .init(target: $0.target, before: $0.before, after: $0.after)
        }, attachmentReferences: operation.attachmentReferences.sorted())
        return Self.hash(try Self.encoder().encode(input))
    }

    private static func directoryVersion(_ url: URL) throws -> DirectoryVersion {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw StoreError.invalidTarget(url.lastPathComponent)
        }
        return .init(path: url.path, device: info.st_dev, inode: info.st_ino,
                     birthSeconds: info.st_birthtimespec.tv_sec, birthNanoseconds: info.st_birthtimespec.tv_nsec)
    }

    private static func isDirectory(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw posixError(url)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw StoreError.invalidTarget(url.lastPathComponent) }
        return true
    }

    private static func ensureDirectory(_ url: URL, intermediate: Bool, mode: UInt16) throws {
        if try isDirectory(url) { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: intermediate,
                                                    attributes: [.posixPermissions: mode])
        } catch {
            // An independent helper may have initialized the library before it acquired flock.
            guard (try? isDirectory(url)) == true else { throw error }
        }
        guard try isDirectory(url) else { throw StoreError.invalidTarget(url.lastPathComponent) }
    }

    private static func version(_ info: stat, digest: String) -> FileVersion {
        .init(sha256: digest, device: info.st_dev, inode: info.st_ino, birthSeconds: info.st_birthtimespec.tv_sec,
              birthNanoseconds: info.st_birthtimespec.tv_nsec, modifiedSeconds: info.st_mtimespec.tv_sec,
              modifiedNanoseconds: info.st_mtimespec.tv_nsec, mode: info.st_mode)
    }

    private static func samePhysicalFile(_ current: FileVersion?, _ previous: FileVersion) -> Bool {
        guard let current else { return false }
        return current.device == previous.device && current.inode == previous.inode
            && current.birthSeconds == previous.birthSeconds && current.birthNanoseconds == previous.birthNanoseconds
    }

    private static func fileMode(_ previous: Snapshot) -> mode_t {
        mode_t(previous.version.map { $0.mode & 0o777 } ?? 0o600)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func posixError(_ url: URL) -> NSError {
        let code = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }

    // MARK: - Exact and localized Markdown inverse

    private typealias BlockChange = ReversibleOperation.BlockChange

    private static func makeHunks(_ supplied: [BlockChange]?, from before: Data, to after: Data,
                                  title: String) throws -> [BlockChange] {
        if let supplied {
            let result = supplied.sorted { $0.afterOffset < $1.afterOffset }
            guard Set(result.map(\.blockID)).count == result.count,
                  try applyOriginalOffsets(result, to: after, name: title) == before else {
                throw StoreError.invalidBlock(title)
            }
            return result
        }
        guard before != after else { return [] }
        let oldLines = lines(in: before)
        let newLines = lines(in: after)
        // Bound the worst-case line differ. Large wholesale edits still support exact undo.
        guard oldLines.count + newLines.count <= 2400 else {
            return [makeHunk(before: before, after: after, offset: 0)]
        }
        let changes = newLines.difference(from: oldLines)
        let removed = Set(changes.removals.compactMap { change -> Int? in
            if case .remove(let offset, _, _) = change { return offset }
            return nil
        })
        let inserted = Set(changes.insertions.compactMap { change -> Int? in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        var oldIndex = 0
        var newIndex = 0
        var offset = 0
        var hunks: [BlockChange] = []
        while oldIndex < oldLines.count || newIndex < newLines.count {
            let start = offset
            var prior = Data()
            var revised = Data()
            while removed.contains(oldIndex) {
                prior.append(oldLines[oldIndex])
                oldIndex += 1
            }
            while inserted.contains(newIndex) {
                revised.append(newLines[newIndex])
                offset += newLines[newIndex].count
                newIndex += 1
            }
            if !prior.isEmpty || !revised.isEmpty {
                hunks.append(makeHunk(before: prior, after: revised, offset: start))
            }
            if oldIndex == oldLines.count, newIndex == newLines.count { break }
            guard oldIndex < oldLines.count, newIndex < newLines.count, oldLines[oldIndex] == newLines[newIndex] else {
                return [makeHunk(before: before, after: after, offset: 0)]
            }
            offset += newLines[newIndex].count
            oldIndex += 1
            newIndex += 1
        }
        guard try applyOriginalOffsets(hunks, to: after, name: title) == before else {
            throw StoreError.invalidBlock(title)
        }
        return hunks
    }

    private static func lines(in bytes: Data) -> [Data] {
        var result: [Data] = []
        var start = 0
        for (index, byte) in bytes.enumerated() where byte == 0x0a {
            result.append(Data(bytes[start...index]))
            start = index + 1
        }
        if start < bytes.count { result.append(Data(bytes[start...])) }
        return result
    }

    private static func makeHunk(before: Data, after: Data, offset: Int) -> BlockChange {
        let prefix = zip(before, after).prefix { $0 == $1 }.count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
            .prefix { $0 == $1 }.count
        let removed = Data(before.dropFirst(prefix).dropLast(suffix))
        let added = Data(after.dropFirst(prefix).dropLast(suffix))
        let location = offset + prefix
        var identity = Data("\(location)\u{0}\(removed.count)\u{0}".utf8)
        identity.append(removed)
        identity.append(added)
        return .init(blockID: hash(identity), afterOffset: location, before: removed, after: added)
    }

    private static func applyOriginalOffsets(_ hunks: [BlockChange], to input: Data, name: String) throws -> Data {
        var result = input
        var previous = input.count
        for edit in hunks.reversed() {
            guard edit.afterOffset >= 0, edit.afterOffset <= previous,
                  edit.after.count <= previous - edit.afterOffset else { throw StoreError.invalidBlock(name) }
            let end = edit.afterOffset + edit.after.count
            guard result[edit.afterOffset..<end] == edit.after else { throw StoreError.invalidBlock(name) }
            result.replaceSubrange(edit.afterOffset..<end, with: edit.before)
            previous = edit.afterOffset
        }
        return result
    }

    private static func localizedInverse(current: Data, reviewed: Data, before: Data, hunks: [BlockChange],
                                         name: String) throws -> Data {
        guard !hunks.isEmpty, try applyOriginalOffsets(hunks, to: reviewed, name: name) == before else {
            throw StoreError.invalidBlock(name)
        }
        var inverse: [(offset: Int, size: Int, bytes: Data)] = []
        var mapped: [Range<Int>] = []
        for hunk in hunks {
            let start = hunk.afterOffset
            let end = start + hunk.after.count
            let left = leftAnchor(in: reviewed, at: start)
            let right = rightAnchor(in: reviewed, at: end)
            let present = locations(of: hunk.after, in: current, left: left, right: right,
                                    uniqueInReviewed: !hunk.after.isEmpty && occurrences(of: hunk.after, in: reviewed).count == 1)
            let already = locations(of: hunk.before, in: current, left: left, right: right, uniqueInReviewed: false)
            let next: Range<Int>
            if present.count == 1, already.isEmpty, let offset = present.first {
                inverse.append((offset, hunk.after.count, hunk.before))
                next = offset..<(offset + hunk.after.count)
            } else if present.isEmpty, already.count == 1, let offset = already.first {
                // The same reviewed change can already have been undone in the editor.
                next = offset..<(offset + hunk.before.count)
            } else {
                throw StoreError.invalidBlock(name)
            }
            if let previous = mapped.last, previous.upperBound > next.lowerBound || previous.lowerBound == next.lowerBound {
                throw StoreError.invalidBlock(name)
            }
            mapped.append(next)
        }
        var result = current
        for change in inverse.reversed() {
            result.replaceSubrange(change.offset..<(change.offset + change.size), with: change.bytes)
        }
        return result
    }

    private static func leftAnchor(in content: Data, at index: Int) -> Data {
        let slice = content[max(0, index - 96)..<index]
        // Keep the last neighboring nonempty line plus intervening separators.
        var hadText = false
        for position in slice.indices.reversed() {
            let byte = slice[position]
            if byte == 0x0a, hadText { return Data(slice[(position + 1)...]) }
            if ![0x0a, 0x0d, 0x20, 0x09].contains(byte) { hadText = true }
        }
        return Data(slice)
    }

    private static func rightAnchor(in content: Data, at index: Int) -> Data {
        let slice = content[index..<min(content.count, index + 96)]
        var hadText = false
        for position in slice.indices {
            let byte = slice[position]
            if byte == 0x0a, hadText { return Data(slice[...position]) }
            if ![0x0a, 0x0d, 0x20, 0x09].contains(byte) { hadText = true }
        }
        return Data(slice)
    }

    private static func locations(of text: Data, in document: Data, left: Data, right: Data,
                                  uniqueInReviewed: Bool) -> [Int] {
        let candidates: [Int]
        if !text.isEmpty {
            candidates = occurrences(of: text, in: document)
        } else if !left.isEmpty {
            candidates = occurrences(of: left, in: document).map { $0 + left.count }
        } else if !right.isEmpty {
            candidates = occurrences(of: right, in: document)
        } else {
            return []
        }
        func boundaries(at offset: Int) -> (left: Bool, right: Bool, beginsOnLine: Bool, endsOnLine: Bool) {
            let end = offset + text.count
            let beginsOnLine = offset == 0 || document[offset - 1] == 0x0a || text.first == 0x0a
            let endsOnLine = end == document.count || document[end] == 0x0a || text.last == 0x0a
            let leftMatches = left.isEmpty ? beginsOnLine : offset >= left.count && document[(offset - left.count)..<offset] == left
            let rightMatches = right.isEmpty ? endsOnLine : right.count <= document.count - end && document[end..<(end + right.count)] == right
            return (leftMatches, rightMatches, beginsOnLine, endsOnLine)
        }
        let fullyAnchored = candidates.filter { offset in
            let alignment = boundaries(at: offset)
            return alignment.left && alignment.right
        }
        if !fullyAnchored.isEmpty { return fullyAnchored }
        // A unique reviewed block can survive edits to separate neighboring paragraphs.
        // A substring of a manually lengthened line is not the same unchanged block.
        guard !text.isEmpty, uniqueInReviewed, candidates.count == 1, let offset = candidates.first else { return [] }
        let alignment = boundaries(at: offset)
        return (alignment.left || alignment.beginsOnLine) && (alignment.right || alignment.endsOnLine) ? [offset] : []
    }

    private static func occurrences(of text: Data, in document: Data) -> [Int] {
        guard !text.isEmpty else { return [] }
        var cursor = 0
        var matches: [Int] = []
        while cursor < document.count, matches.count < 512,
              let match = document.range(of: text, options: [], in: cursor..<document.count) {
            matches.append(match.lowerBound)
            cursor = match.lowerBound + 1
        }
        return matches
    }

    private func attachmentNames(in bytes: Data?) -> Set<String> {
        guard let bytes, let text = String(data: bytes, encoding: .utf8) else { return [] }
        if let attachmentReferencesInMarkdown { return attachmentReferencesInMarkdown(text) }
        return Self.markdownAttachmentNames(in: text)
    }

    private static func markdownAttachmentNames(in text: String) -> Set<String> {
        guard let pattern = try? NSRegularExpression(pattern: #"attachments/([^)/\]>"\r\n]+)"#) else { return [] }
        let source = text as NSString
        return Set(pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            let raw = source.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { return nil }
            return raw.removingPercentEncoding ?? raw
        })
    }
}
