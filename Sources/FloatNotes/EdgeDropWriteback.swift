import AppKit
import CryptoKit

/// A drop is an explicit local append, with the WAL as its only publication path.
@MainActor
enum EdgeDropWriteback {
    typealias Completion = (Result<ReversibleOperationStore.Record, Error>) -> Void

    struct FrozenTarget: Sendable {
        fileprivate let identity: NoteAppearanceIdentity
        fileprivate let id: String
        fileprivate let expected: ReversibleOperation.Snapshot
        fileprivate let capturedAt: Date
    }

    static func prepare(_ identity: NoteAppearanceIdentity, capturedAt: Date = Date()) throws -> FrozenTarget {
        guard MeetingPrivacyShield.allowsSensitivePresentation, !NoteWindowManager.shared.isChangingNotesDirectory else {
            throw CocoaError(.userCancelled)
        }
        let notes = NoteStore.shared
        guard notes.appearanceLibraryID() == identity.libraryID, let id = notes.resolveAppearanceIdentity(identity) else {
            throw NoteActionRouter.TargetUnavailable()
        }
        let expected = try notes.aiSnapshot(id)
        guard expected.data != nil else { throw LibraryOperations.Failure.versionChanged(id) }
        return .init(identity: identity, id: id, expected: expected, capturedAt: capturedAt)
    }

    static func append(_ payload: EdgeDropPayload, to identity: NoteAppearanceIdentity,
                       permitted: @escaping @MainActor () -> Bool, capturedAt: Date = Date(),
                       completion: @escaping Completion = { _ in }) {
        guard permitted(), MeetingPrivacyShield.allowsSensitivePresentation else {
            completion(.failure(CocoaError(.userCancelled)))
            return
        }
        do {
            let target = try prepare(identity, capturedAt: capturedAt)
            append(payload, to: target, permitted: permitted, completion: completion)
        } catch {
            LibraryOperations.shared.presentResult(.failure(error))
            completion(.failure(error))
        }
    }

    static func append(_ payload: EdgeDropPayload, to target: FrozenTarget,
                       permitted: @escaping @MainActor () -> Bool, completion: @escaping Completion = { _ in }) {
        guard permitted(), MeetingPrivacyShield.allowsSensitivePresentation else {
            completion(.failure(CocoaError(.userCancelled)))
            return
        }
        let notes = NoteStore.shared
        let operations = LibraryOperations.shared
        let (identity, id, expected, capturedAt) = (target.identity, target.id, target.expected, target.capturedAt)
        operations.commitWithEditors([id], library: identity.libraryID, requireCleanEditors: true, make: {
            try MainActor.assumeIsolated {
                guard permitted(), MeetingPrivacyShield.allowsSensitivePresentation,
                      notes.resolveAppearanceIdentity(identity) == id else { throw CocoaError(.userCancelled) }
                guard try notes.aiSnapshot(id) == expected else { throw LibraryOperations.Failure.versionChanged(id) }
                return try makeOperation(payload, id: id, library: identity.libraryID, capturedAt: capturedAt,
                                         expected: expected, store: operations.ready(expectedLibraryID: identity.libraryID))
            }
        }, completion: { result in
            if case .success(let record) = result {
                operations.showCommitted(record, message: L10n.text("已追加至「\(id)」 · 点击撤销"))
            } else {
                operations.presentResult(result)
            }
            completion(result)
        })
    }

    static func makeOperation(_ payload: EdgeDropPayload, id: String, library: UUID, capturedAt: Date,
                              expected: ReversibleOperation.Snapshot,
                              store: ReversibleOperationStore) throws -> ReversibleOperation {
        guard let original = expected.data, let markdown = String(data: original, encoding: .utf8) else {
            throw LibraryOperations.Failure.invalidContent
        }
        var names: [String] = []
        var known: Set<String> = []
        var changes: [ReversibleOperation.Change] = []
        for picture in payload.images {
            let hash = SHA256.hash(data: picture.bytes).map { String(format: "%02x", $0) }.joined()
            let name = "drop-\(hash).jpg"
            guard known.insert(name).inserted else { continue }
            let target = ReversibleOperation.Target.attachment(name)
            let before = try store.snapshot(target)
            guard before.data == nil || before.data == picture.bytes else {
                throw ReversibleOperationStore.StoreError.fileChanged(name)
            }
            names.append(name)
            // A no-op change validates a reused attachment's version before the note is installed.
            changes.append(.init(target: target, before: before.data, after: picture.bytes, expectedVersion: before.version))
        }
        let separator = Self.separator(after: original)
        let capture = try payload.markdown(capturedAt: capturedAt, attachmentNames: names)
        // Append only. Preserve BOM, line endings, and all pre-existing bytes for Undo.
        let newline = markdown.contains("\r\n") && !markdown.replacingOccurrences(of: "\r\n", with: "").contains("\n")
            ? "\r\n" : "\n"
        let appended = original + Data((separator + capture).replacingOccurrences(of: "\n", with: newline).utf8)
        let combined = String(decoding: appended, as: UTF8.self)
        changes.append(.init(target: .note(id), before: original, after: appended, expectedVersion: expected.version))
        return .init(libraryID: library, kind: .dropToNote, title: L10n.text("边签投放 · \(id)"), changes: changes,
                     attachmentReferences: Set(names).union(DraftAttachmentReferences.inMarkdown(combined)), date: capturedAt)
    }

    private static func separator(after original: Data) -> String {
        if original.isEmpty || original.suffix(2) == Data([10, 10]) || original.suffix(4) == Data([13, 10, 13, 10]) { return "" }
        if original.last == 10 { return "\n" }
        return "\n\n"
    }
}
