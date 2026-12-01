import CoreFoundation
import Darwin
import Foundation

struct NoteAppearanceOverrides: Codable, Equatable, Sendable {
    var background: String? = nil
    var theme: String? = nil
    var opacity: Double? = nil
}

struct NoteAppearanceIdentity: Codable, Hashable, Sendable {
    let libraryID: UUID
    let noteID: UUID
}

/// Keeps the UUIDs and overrides outside the user's Markdown library.
final class NoteAppearanceStore: @unchecked Sendable {
    enum StoreError: LocalizedError {
        case staleIdentity
        case unsupportedMetadata
        case invalidOverrides

        var errorDescription: String? {
            switch self {
            case .staleIdentity: return "这篇笔记已移走、被替换或不在当前笔记目录。请重新打开。"
            case .unsupportedMetadata: return "悬页无法读取这份版本的外观设置。原设置已保留。"
            case .invalidOverrides: return "外观设置中有无效的主题或透明度。"
            }
        }
    }

    private struct FileAnchor: Codable, Equatable {
        let volume: String
        let fileNumber: UInt64
        let birthSeconds: Int64
        let birthNanoseconds: Int64
    }

    private struct FileObservation {
        let anchor: FileAnchor
        let device: dev_t
        let linkCount: nlink_t
    }

    private struct LibraryLocation {
        let url: URL
        let observation: FileObservation
    }

    private struct Note: Codable {
        var filenameID: String
        var anchor: FileAnchor
        var overrides = NoteAppearanceOverrides()
    }

    private struct Library: Codable {
        let path: String
        let anchor: FileAnchor
        var notes: [UUID: Note] = [:]

        func noteID(named filenameID: String, anchoredBy anchor: FileAnchor) -> UUID? {
            notes.first { $0.value.filenameID == filenameID && $0.value.anchor == anchor }?.key
        }
    }

    private struct Metadata: Codable {
        var version = 1
        var legacyMigrated = false
        var libraries: [UUID: Library] = [:]
    }

    private struct LegacyBackup: Codable {
        let libraryPath: String
        let libraryAnchor: FileAnchor?
        let notesAtMigration: [String: FileAnchor]
        let rawPreferences: Data
    }

    private static let legacyPrefixes = ["bg.", "theme.", "opacity."]
    private static let themes = ["auto", "light", "dark"]
    private let directory: URL
    private let lock = NSLock()
    private var cached: Metadata?
    private var metadataURL: URL { directory.appendingPathComponent("note-appearance.json") }
    private var backupURL: URL { directory.appendingPathComponent("legacy-appearance-backup.plist") }

    init(directory: URL) { self.directory = directory }

    static func privateDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["FLOATNOTES_APPEARANCE_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.xy.floatnotes.cli"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("appearance", isDirectory: true)
    }

    /// Only startup may supply legacy settings and create the migration binding. A later
    /// library switch can resume a saved migration, but cannot bind a different library.
    func activate(_ root: URL, migrating legacy: [String: Any]? = nil) throws {
        try lock.withLock {
            var state = try metadata()
            guard !state.legacyMigrated else { return }
            let path = root.resolvingSymlinksInPath().standardizedFileURL
            let location = Self.location(at: path)
            let backup: LegacyBackup
            if let data = try contentsIfPresent(of: backupURL) {
                backup = try PropertyListDecoder().decode(LegacyBackup.self, from: data)
            } else {
                guard let legacy else { return }
                let relevant = legacy.filter { key, _ in Self.legacyPrefixes.contains { key.hasPrefix($0) } }
                if relevant.isEmpty {
                    state.legacyMigrated = true
                    try persist(state)
                    return
                }
                let raw = try PropertyListSerialization.data(fromPropertyList: relevant, format: .binary, options: 0)
                var anchors: [String: FileAnchor] = [:]
                if let location, let present = try? Self.noteNames(in: location) {
                    let names = Set(relevant.keys.compactMap { key -> String? in
                        guard let prefix = Self.legacyPrefixes.first(where: { key.hasPrefix($0) }) else { return nil }
                        return String(key.dropFirst(prefix.count))
                    })
                    // A case-insensitive lookup alone could wrongly attach a stale key.
                    for name in names.intersection(present) {
                        anchors[name] = Self.observation(for: name, in: location)?.anchor
                    }
                }
                backup = LegacyBackup(libraryPath: path.path, libraryAnchor: location?.observation.anchor,
                                      notesAtMigration: anchors, rawPreferences: raw)
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try write(encoder.encode(backup), to: backupURL)
            }
            guard backup.libraryPath == path.path else { return }
            if let location, location.observation.anchor == backup.libraryAnchor,
               !backup.notesAtMigration.isEmpty {
                let value = try PropertyListSerialization.propertyList(from: backup.rawPreferences, options: [], format: nil)
                guard let preferences = value as? [String: Any] else { throw StoreError.unsupportedMetadata }
                migrate(backup.notesAtMigration, preferences: preferences, in: location, state: &state)
            }
            state.legacyMigrated = true
            try persist(state)
        }
    }

    func libraryIdentity(in root: URL, create: Bool) throws -> UUID? {
        try lock.withLock {
            guard let location = Self.location(at: root) else { return nil }
            var state = try metadata()
            if let existing = libraryID(in: location, state: state) { return existing }
            guard create else { return nil }
            let id = UUID()
            state.libraries[id] = Library(path: location.url.path, anchor: location.observation.anchor)
            try persist(state)
            return id
        }
    }

    /// Update only a known, unambiguous external rename so a watcher never assigns an
    /// identity to an unrelated same-title file while refreshing the edge rail.
    func reconcileExistingFilename(_ name: String, in root: URL) throws {
        try lock.withLock {
            guard let location = Self.location(at: root),
                  let physical = Self.observation(for: name, in: location), physical.linkCount == 1 else { return }
            var state = try metadata()
            guard let id = libraryID(in: location, state: state), var library = state.libraries[id],
                  library.noteID(named: name, anchoredBy: physical.anchor) == nil else { return }
            let matches = library.notes.filter { $0.value.anchor == physical.anchor }
            guard matches.count == 1, let match = matches.first else { return }
            let old = match.value.filenameID
            if Self.observation(for: old, in: location)?.anchor == physical.anchor {
                let names = try Self.noteNames(in: location)
                guard !names.contains(old), names.contains(name) else { return }
            }
            library.notes[match.key]?.filenameID = name
            state.libraries[id] = library
            try persist(state)
        }
    }

    func identity(for filenameID: String, in root: URL) throws -> NoteAppearanceIdentity? {
        try lock.withLock {
            guard let location = Self.location(at: root),
                  let observed = Self.observation(for: filenameID, in: location) else { return nil }
            var state = try metadata()
            let libraryID = libraryID(in: location, state: state) ?? UUID()
            var library = state.libraries[libraryID] ?? Library(path: location.url.path, anchor: location.observation.anchor)

            if let existing = library.noteID(named: filenameID, anchoredBy: observed.anchor) {
                return NoteAppearanceIdentity(libraryID: libraryID, noteID: existing)
            }

            // An external rename can follow a uniquely identified regular file. Hard links
            // or two historic records on the same anchor do not provide that evidence.
            if observed.linkCount == 1 {
                let matches = library.notes.filter { $0.value.anchor == observed.anchor }
                if matches.count == 1, let old = matches.first {
                    let oldName = old.value.filenameID
                    let oldPathStillMatches = Self.observation(for: oldName, in: location)?.anchor == observed.anchor
                    let names = oldPathStillMatches ? try? Self.noteNames(in: location) : nil
                    if !oldPathStillMatches || (names?.contains(oldName) == false && names?.contains(filenameID) == true) {
                        library.notes[old.key]?.filenameID = filenameID
                        state.libraries[libraryID] = library
                        try persist(state)
                    }
                    return NoteAppearanceIdentity(libraryID: libraryID, noteID: old.key)
                }
            }

            let noteID = UUID()
            library.notes[noteID] = Note(filenameID: filenameID, anchor: observed.anchor)
            state.libraries[libraryID] = library
            try persist(state)
            return NoteAppearanceIdentity(libraryID: libraryID, noteID: noteID)
        }
    }

    func resolve(_ identity: NoteAppearanceIdentity, in root: URL) throws -> String? {
        try lock.withLock { try resolvedNote(identity, in: root)?.filenameID }
    }

    func overrides(for identity: NoteAppearanceIdentity, in root: URL) throws -> NoteAppearanceOverrides? {
        try lock.withLock { try resolvedNote(identity, in: root)?.overrides }
    }

    @discardableResult
    func set(_ value: NoteAppearanceOverrides, for identity: NoteAppearanceIdentity, in root: URL) throws -> Bool {
        try lock.withLock {
            if let theme = value.theme, !Self.themes.contains(theme) { throw StoreError.invalidOverrides }
            if let opacity = value.opacity, !(0.35...1).contains(opacity) { throw StoreError.invalidOverrides }
            guard var note = try resolvedNote(identity, in: root) else { throw StoreError.staleIdentity }
            guard note.overrides != value else { return false }
            note.overrides = value
            var state = try metadata()
            state.libraries[identity.libraryID]?.notes[identity.noteID] = note
            try persist(state)
            return true
        }
    }

    func noteRenamed(from old: String, to new: String, in root: URL) throws {
        try lock.withLock {
            guard let location = Self.location(at: root), let target = Self.observation(for: new, in: location) else { return }
            var state = try metadata()
            guard let libraryID = libraryID(in: location, state: state),
                  let noteID = state.libraries[libraryID]?.noteID(named: old, anchoredBy: target.anchor) else { return }
            state.libraries[libraryID]?.notes[noteID]?.filenameID = new
            try persist(state)
        }
    }

    /// Observe our own atomic replacement while the staged file descriptor pins its physical
    /// identity. Foundation may retain the old creation date on the replacement, so a staged
    /// birth time alone is not a handoff. Markdown save success stays independent of appearance.
    func replaceNote(at destination: URL, with staged: URL) throws {
        try preservingNoteIdentity(at: destination, staged: staged) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
        }
    }

    func preservingNoteIdentity(at destination: URL, staged: URL, publish: () throws -> Void) throws {
        try lock.withLock {
            let root = destination.deletingLastPathComponent()
            let filenameID = destination.deletingPathExtension().lastPathComponent
            guard let location = Self.location(at: root), let before = Self.observation(for: filenameID, in: location),
                  var state = try? metadata(), let libraryID = libraryID(in: location, state: state),
                  let noteID = state.libraries[libraryID]?.noteID(named: filenameID, anchoredBy: before.anchor) else {
                try publish()
                return
            }

            let fd = Darwin.open(staged.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            defer { if fd >= 0 { Darwin.close(fd) } }
            try publish()
            guard fd >= 0, let current = Self.location(at: root),
                  current.observation.anchor == location.observation.anchor,
                  let after = Self.observation(for: filenameID, in: current), after.anchor != before.anchor else { return }
            do {
                var stagedStat = stat()
                guard fstat(fd, &stagedStat) == 0, stagedStat.st_dev == after.device,
                      stagedStat.st_ino == after.anchor.fileNumber else { return }
                state.libraries[libraryID]?.notes[noteID]?.anchor = after.anchor
                try persist(state)
            } catch {
                NSLog("[NoteAppearance] Could not update appearance identity after saving a note (error %ld)", (error as NSError).code)
            }
        }
    }

    /// Recovery has already verified which staged file was displaced. Rebind only a
    /// known UUID that still points to that exact physical file, with no filename guess.
    func reconcilePublishedNote(at destination: URL, displaced: URL) throws {
        try lock.withLock {
            let id = destination.deletingPathExtension().lastPathComponent
            guard let location = Self.location(at: destination.deletingLastPathComponent()),
                  let current = Self.observation(for: id, in: location) else { return }
            var stagedStat = stat()
            guard lstat(displaced.path, &stagedStat) == 0, stagedStat.st_mode & S_IFMT == S_IFREG,
                  stagedStat.st_dev == current.device,
                  let displacedFile = Self.observation(stat: stagedStat, volume: current.anchor.volume) else { return }
            var state = try metadata()
            guard let libraryID = libraryID(in: location, state: state),
                  let library = state.libraries[libraryID],
                  library.noteID(named: id, anchoredBy: current.anchor) == nil,
                  let noteID = library.noteID(named: id, anchoredBy: displacedFile.anchor) else { return }
            state.libraries[libraryID]?.notes[noteID]?.anchor = current.anchor
            try persist(state)
        }
    }

    // MARK: - Physical identity and migration

    private static func location(at url: URL) -> LibraryLocation? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        guard lstat(canonical.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let volume = (try? canonical.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
            ?? "device:\(info.st_dev)"
        guard let observed = observation(stat: info, volume: volume) else { return nil }
        return LibraryLocation(url: canonical, observation: observed)
    }

    private static func observation(for id: String, in location: LibraryLocation) -> FileObservation? {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains("\0") else { return nil }
        let target = location.url.appendingPathComponent(id).appendingPathExtension("md")
        var info = stat()
        guard lstat(target.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_dev == location.observation.device else { return nil }
        return observation(stat: info, volume: location.observation.anchor.volume)
    }

    private static func observation(stat: stat, volume: String) -> FileObservation? {
        let birth = stat.st_birthtimespec
        guard stat.st_ino > 0, birth.tv_sec > 0 else { return nil }
        let anchor = FileAnchor(volume: volume, fileNumber: stat.st_ino,
                                birthSeconds: Int64(birth.tv_sec), birthNanoseconds: Int64(birth.tv_nsec))
        return FileObservation(anchor: anchor, device: stat.st_dev, linkCount: stat.st_nlink)
    }

    private static func noteNames(in location: LibraryLocation) throws -> Set<String> {
        let entries = try FileManager.default.contentsOfDirectory(at: location.url, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])
        return Set(entries.lazy.filter { $0.pathExtension == "md" }.map { $0.deletingPathExtension().lastPathComponent })
    }

    private func libraryID(in location: LibraryLocation, state: Metadata) -> UUID? {
        state.libraries.first { $0.value.path == location.url.path && $0.value.anchor == location.observation.anchor }?.key
    }

    private func resolvedNote(_ identity: NoteAppearanceIdentity, in root: URL) throws -> Note? {
        guard let location = Self.location(at: root) else { return nil }
        var state = try metadata()
        guard let library = state.libraries[identity.libraryID], library.path == location.url.path,
              library.anchor == location.observation.anchor, var note = library.notes[identity.noteID] else { return nil }
        if Self.observation(for: note.filenameID, in: location)?.anchor == note.anchor { return note }

        guard library.notes.values.filter({ $0.anchor == note.anchor }).count == 1 else { return nil }
        let candidates = try Self.noteNames(in: location).filter { name in
            guard let observed = Self.observation(for: name, in: location) else { return false }
            return observed.linkCount == 1 && observed.anchor == note.anchor
        }
        guard candidates.count == 1, let name = candidates.first else { return nil }
        note.filenameID = name
        state.libraries[identity.libraryID]?.notes[identity.noteID] = note
        try persist(state)
        return note
    }

    private func migrate(_ candidates: [String: FileAnchor], preferences: [String: Any], in location: LibraryLocation,
                         state: inout Metadata) {
        let libraryID = libraryID(in: location, state: state) ?? UUID()
        var library = state.libraries[libraryID] ?? Library(path: location.url.path, anchor: location.observation.anchor)
        for (filenameID, anchor) in candidates {
            guard Self.observation(for: filenameID, in: location)?.anchor == anchor,
                  library.noteID(named: filenameID, anchoredBy: anchor) == nil else { continue }
            let opacity = (preferences["opacity.\(filenameID)"] as? NSNumber).flatMap { number -> Double? in
                guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
                return min(max(number.doubleValue, 0.35), 1)
            }
            let theme = (preferences["theme.\(filenameID)"] as? String).flatMap { Self.themes.contains($0) ? $0 : nil }
            let value = NoteAppearanceOverrides(background: preferences["bg.\(filenameID)"] as? String, theme: theme, opacity: opacity)
            if value != .init() { library.notes[UUID()] = Note(filenameID: filenameID, anchor: anchor, overrides: value) }
        }
        if !library.notes.isEmpty { state.libraries[libraryID] = library }
    }

    // All disk operations below run under lock. A malformed file is surfaced rather than overwritten.
    private func metadata() throws -> Metadata {
        if let cached { return cached }
        let state = try contentsIfPresent(of: metadataURL).map { try JSONDecoder().decode(Metadata.self, from: $0) } ?? Metadata()
        guard state.version == 1 else { throw StoreError.unsupportedMetadata }
        cached = state
        return state
    }

    private func persist(_ state: Metadata) throws {
        try write(JSONEncoder().encode(state), to: metadataURL)
        cached = state
    }

    private func contentsIfPresent(of url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let staged = directory.appendingPathComponent(".appearance-\(UUID()).tmp")
        let fd = Darwin.open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: staged) }
        try file.write(contentsOf: data)
        try file.close()
        guard Darwin.rename(staged.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
