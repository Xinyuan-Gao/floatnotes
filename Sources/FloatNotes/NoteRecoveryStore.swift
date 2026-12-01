import Foundation

struct NoteWriteConflict: Codable, Equatable, Identifiable {
    let id: UUID
    let libraryID: UUID
    let noteID: String
    let before: Data?
    let local: Data
    let external: Data?
    let updatedAt: Date
}

struct NoteRecoveryStore {
    let directory: URL

    func url(for record: NoteWriteConflict) -> URL {
        folder(for: record.libraryID).appendingPathComponent(record.id.uuidString + ".json")
    }

    private func folder(for library: UUID) -> URL {
        directory.appendingPathComponent(library.uuidString, isDirectory: true)
            .appendingPathComponent("recovery", isDirectory: true)
    }

    func save(_ record: NoteWriteConflict) throws {
        let folder = folder(for: record.libraryID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let path = url(for: record)
        let expected = try ReversibleOperationStore.snapshot(at: path)
        let encoded = try JSONEncoder().encode(record)
        // WAL publication creates staged private data with owner-only permissions.
        try ReversibleOperationStore.publish(data: encoded, to: path, expecting: expected)
    }

    func list(library: UUID) throws -> [NoteWriteConflict] {
        let base = folder(for: library)
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return []
        }
        return try files.filter { $0.pathExtension == "json" }.map { file in
            guard let bytes = try ReversibleOperationStore.snapshot(at: file).data else { throw CocoaError(.fileReadNoSuchFile) }
            let record = try JSONDecoder().decode(NoteWriteConflict.self, from: bytes)
            guard record.libraryID == library, record.id.uuidString + ".json" == file.lastPathComponent else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return record
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func protectedReferences(library: UUID) throws -> Set<String> {
        var names: Set<String> = []
        for record in try list(library: library) {
            for data in [record.before, record.local, record.external].compactMap({ $0 }) {
                names.formUnion(DraftAttachmentReferences.inMarkdown(String(decoding: data, as: UTF8.self)))
            }
        }
        return names
    }

    func export(_ record: NoteWriteConflict, to destination: URL) throws {
        let absent = ReversibleOperation.Snapshot(data: nil, version: nil)
        try ReversibleOperationStore.publish(data: record.local, to: destination, expecting: absent)
    }

    func remove(_ record: NoteWriteConflict) throws {
        let path = url(for: record)
        let expected = try ReversibleOperationStore.snapshot(at: path)
        guard let data = expected.data,
              try JSONDecoder().decode(NoteWriteConflict.self, from: data) == record else {
            throw CocoaError(.fileLocking)
        }
        try ReversibleOperationStore.publish(data: nil, to: path, expecting: expected)
    }
}
