import Foundation

/// Directory pins use the same physical library/note UUIDs as note appearance.
/// They never write Markdown, filenames, mtimes, or floating-window levels.
final class NoteLibraryPinStore {
    static let shared = NoteLibraryPinStore(directory: NoteAppearanceStore.privateDirectory())
    private struct State: Codable {
        var version = 1
        var pins: Set<NoteAppearanceIdentity> = []
    }
    private let url: URL
    private let lock = NSLock()
    init(directory: URL) { url = directory.appendingPathComponent("library-pins.json") }

    func all() throws -> Set<NoteAppearanceIdentity> { try lock.withLock { try load().pins } }

    func set(_ pinned: Bool, for identity: NoteAppearanceIdentity) throws {
        try lock.withLock {
            var state = try load()
            if pinned { state.pins.insert(identity) } else { state.pins.remove(identity) }
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(state).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    private func load() throws -> State {
        guard FileManager.default.fileExists(atPath: url.path) else { return State() }
        let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
        guard state.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return state
    }
}
