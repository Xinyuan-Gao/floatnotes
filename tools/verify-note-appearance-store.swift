import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw TestFailure(description: message) }
}

private func unwrap<Value>(_ value: Value?, _ message: String) throws -> Value {
    guard let value else { throw TestFailure(description: message) }
    return value
}

@main
struct VerifyNoteAppearanceStore {
    private static let configured = NoteAppearanceOverrides(background: "none", theme: "auto", opacity: 0.65)

    static func main() {
        do {
            try run("explicit solid and auto round-trip independently of inheritance", testRoundTrip)
            try run("same names in separate libraries stay isolated", testSeparateLibraries)
            try run("migration snapshots only its initial library and existing files", testLegacyMigration)
            try run("legacy names must match the existing directory entry", testLegacyCase)
            try run("restarted migration does not attach legacy settings to replacement", testMigrationRetry)
            try run("owned atomic save and rename preserve identity", testOwnedChanges)
            try run("external replacement with a reused filename cannot claim identity", testExternalReplacement)
            try run("unambiguous external rename resolves by file identity", testExternalRename)
            try run("a second hard-link name never shares a note's settings", testHardLinks)
            try run("symlinks and recreated library directory fail closed", testUntrustedPaths)
            try run("malformed metadata remains recoverable and is never overwritten", testCorruptMetadata)
            try run("state and raw backup files are owner-readable only", testPermissions)
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run(_ name: String, _ test: (URL, URL, NoteAppearanceStore) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("appearance-check-\(UUID())")
        let library = base.appendingPathComponent("library", isDirectory: true)
        let metadata = base.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        do {
            try test(library, metadata, NoteAppearanceStore(directory: metadata))
        } catch {
            throw TestFailure(description: "\(name): \(error)")
        }
        print("PASS \(name)")
    }

    private static func note(_ name: String, in root: URL, text: String = "# Test fixture\n") throws -> URL {
        let file = root.appendingPathComponent(name).appendingPathExtension("md")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private static func testRoundTrip(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let markdown = try note("Test", in: root)
        let identity = try unwrap(try store.identity(for: "Test", in: root), "identity missing")
        try expect(try store.overrides(for: identity, in: root) == .init(), "new note did not inherit")
        try expect(try store.set(configured, for: identity, in: root), "changed fields not reported")
        try expect(try !store.set(configured, for: identity, in: root), "duplicate commit reported a change")
        let reopened = NoteAppearanceStore(directory: support)
        try expect(try reopened.identity(for: "Test", in: root) == identity, "UUID did not survive reload")
        try expect(try reopened.overrides(for: identity, in: root) == configured, "`none` or `auto` became inheritance")
        try expect(try reopened.set(.init(), for: identity, in: root), "reset was not saved")
        try expect(try reopened.overrides(for: identity, in: root) == .init(), "reset did not clear each field")
        try expect(try String(contentsOf: markdown, encoding: .utf8) == "# Test fixture\n", "metadata changed Markdown")
    }

    private static func testSeparateLibraries(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let second = root.deletingLastPathComponent().appendingPathComponent("second")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        _ = try note("Shared name", in: root)
        _ = try note("Shared name", in: second)
        let first = try unwrap(try store.identity(for: "Shared name", in: root), "first identity missing")
        let other = try unwrap(try store.identity(for: "Shared name", in: second), "second identity missing")
        try expect(first.libraryID != other.libraryID && first.noteID != other.noteID, "same names share an identity")
        try store.set(configured, for: first, in: root)
        try expect(try store.resolve(first, in: second) == nil, "an action from a different library can resolve")
        try expect(try store.overrides(for: other, in: second) == .init(), "another library inherited the first override")
        do {
            try store.set(configured, for: first, in: second)
            throw TestFailure(description: "stale cross-library action did not throw")
        } catch is NoteAppearanceStore.StoreError {}
    }

    private static func testLegacyMigration(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let prefs: [String: Any] = ["bg.Shared": "none", "theme.Shared": "auto", "opacity.Shared": 0.65,
                                    "bg.Absent": "paper", "bg.Unknown": "removed-texture", "private.other": "exclude"]
        _ = try note("Shared", in: root)
        _ = try note("Unknown", in: root)
        try store.activate(root, migrating: prefs)
        let shared = try unwrap(try store.identity(for: "Shared", in: root), "primary migration identity missing")
        try expect(try store.overrides(for: shared, in: root) == configured, "legacy explicit values changed")
        let unknown = try unwrap(try store.identity(for: "Unknown", in: root), "unknown asset note missing")
        try expect(try store.overrides(for: unknown, in: root)?.background == "removed-texture", "unknown legacy asset was discarded")
        _ = try note("Absent", in: root)
        let second = root.deletingLastPathComponent().appendingPathComponent("third")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        _ = try note("Shared", in: second)
        try store.set(.init(theme: "dark"), for: shared, in: root)
        let restarted = NoteAppearanceStore(directory: support)
        try restarted.activate(second, migrating: prefs)
        try restarted.activate(root, migrating: prefs)
        let new = try unwrap(try restarted.identity(for: "Absent", in: root), "new file identity missing")
        let other = try unwrap(try restarted.identity(for: "Shared", in: second), "other file identity missing")
        try expect(try restarted.overrides(for: new, in: root) == .init(), "a newly named file got legacy data")
        try expect(try restarted.overrides(for: other, in: second) == .init(), "another library got legacy data")
        try expect(try restarted.overrides(for: shared, in: root) == .init(theme: "dark"), "migration overwrote a newer commit")
        let backup = try Data(contentsOf: support.appendingPathComponent("legacy-appearance-backup.plist"))
        try expect(backup.range(of: Data("bg.Absent".utf8)) != nil, "unmatched legacy key was not retained in the backup")
        try expect(backup.range(of: Data("private.other".utf8)) == nil, "unrelated preference leaked into legacy backup")
    }

    private static func testMigrationRetry(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let file = try note("Retry", in: root)
        try store.activate(root, migrating: ["bg.Retry": "paper"])
        // Simulate interruption after the backup but before the metadata commit.
        try FileManager.default.removeItem(at: support.appendingPathComponent("note-appearance.json"))
        try "# A different file".write(to: file, atomically: true, encoding: .utf8)
        let restarted = NoteAppearanceStore(directory: support)
        try restarted.activate(root, migrating: ["bg.Retry": "paper"])
        let identity = try unwrap(try restarted.identity(for: "Retry", in: root), "retry identity missing")
        try expect(try restarted.overrides(for: identity, in: root) == .init(), "retry attached a backup value to a replacement")
    }

    private static func testLegacyCase(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        _ = try note("actual", in: root)
        try store.activate(root, migrating: ["bg.ACTUAL": "paper"])
        let identity = try unwrap(try store.identity(for: "actual", in: root), "actual entry missing")
        try expect(try store.overrides(for: identity, in: root) == .init(), "a case-folded alternate name got legacy data")
    }

    private static func testOwnedChanges(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let file = try note("Before", in: root)
        let identity = try unwrap(try store.identity(for: "Before", in: root), "original identity missing")
        try store.set(configured, for: identity, in: root)
        let staged = root.appendingPathComponent(".staged-write")
        try "# App-created replacement\n".write(to: staged, atomically: false, encoding: .utf8)
        try store.replaceNote(at: file, with: staged)
        let renamed = root.appendingPathComponent("After.md")
        try FileManager.default.moveItem(at: file, to: renamed)
        try store.noteRenamed(from: "Before", to: "After", in: root)
        let reopened = NoteAppearanceStore(directory: support)
        try expect(try reopened.resolve(identity, in: root) == "After", "saved identity lost after app write and rename")
        try expect(try reopened.overrides(for: identity, in: root) == configured, "appearance lost from restarted store")
        _ = try note("Before", in: root)
        let fresh = try unwrap(try reopened.identity(for: "Before", in: root), "reused filename did not acquire an ID")
        try expect(fresh != identity, "old filename reused the new note's UUID")
        try expect(try reopened.overrides(for: fresh, in: root) == .init(), "old appearance leaked to fresh note")
        try expect(try String(contentsOf: renamed, encoding: .utf8) == "# App-created replacement\n", "own write changed content")
    }

    private static func testExternalReplacement(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let file = try note("Reused", in: root)
        let old = try unwrap(try store.identity(for: "Reused", in: root), "original identity missing")
        try store.set(configured, for: old, in: root)
        try "# Test fixture\n".write(to: file, atomically: true, encoding: .utf8)
        try expect(try store.resolve(old, in: root) == nil, "untrusted replacement resolves old UUID")
        let fresh = try unwrap(try store.identity(for: "Reused", in: root), "new identity missing")
        try expect(fresh != old, "same path and body made replacement inherit UUID")
        try expect(try store.overrides(for: fresh, in: root) == .init(), "replacement inherited unrelated appearance")
    }

    private static func testExternalRename(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let old = try note("Old", in: root)
        let identity = try unwrap(try store.identity(for: "Old", in: root), "original identity missing")
        try store.set(configured, for: identity, in: root)
        try FileManager.default.moveItem(at: old, to: root.appendingPathComponent("Moved.md"))
        _ = try note("Old", in: root)
        let newOld = try unwrap(try store.identity(for: "Old", in: root), "recreated path unavailable")
        try expect(newOld != identity, "recreated old path got old UUID")
        try expect(try store.resolve(identity, in: root) == "Moved", "trusted external rename did not resolve")
        try expect(try store.overrides(for: identity, in: root) == configured, "trusted external rename lost appearance")
    }

    private static func testHardLinks(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let original = try note("Original", in: root)
        let identity = try unwrap(try store.identity(for: "Original", in: root), "original identity missing")
        try store.set(configured, for: identity, in: root)
        try FileManager.default.linkItem(at: original, to: root.appendingPathComponent("Alias.md"))
        let alias = try unwrap(try store.identity(for: "Alias", in: root), "hard-link alias identity missing")
        try expect(alias != identity, "alias borrowed a different filename's identity")
        try expect(try store.overrides(for: alias, in: root) == .init(), "alias inherited another filename's appearance")
    }

    private static func testUntrustedPaths(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        let file = try note("Real", in: root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Alias.md"), withDestinationURL: file)
        try expect(try store.identity(for: "Alias", in: root) == nil, "symbolic link claimed an identity")
        try expect(try store.identity(for: "../Other", in: root) == nil, "path outside library was accepted")
        let previous = try unwrap(try store.identity(for: "Real", in: root), "original identity missing")
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        _ = try note("Real", in: root)
        let recreated = try unwrap(try store.identity(for: "Real", in: root), "new library identity unavailable")
        try expect(recreated.libraryID != previous.libraryID, "recreated library reused old identity by path")
        try expect(try store.resolve(previous, in: root) == nil, "stale identity resolved into recreated library")
    }

    private static func testCorruptMetadata(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        _ = try note("Corrupt", in: root)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let state = support.appendingPathComponent("note-appearance.json")
        let damaged = Data("{ deliberately malformed".utf8)
        try damaged.write(to: state)
        do {
            _ = try store.identity(for: "Corrupt", in: root)
            throw TestFailure(description: "corrupt metadata was ignored")
        } catch is DecodingError {}
        try expect(try Data(contentsOf: state) == damaged, "damaged data was overwritten")
    }

    private static func testPermissions(_ root: URL, _ support: URL, _ store: NoteAppearanceStore) throws {
        _ = try note("Private", in: root)
        try store.activate(root, migrating: ["bg.Private": "paper"])
        for name in ["note-appearance.json", "legacy-appearance-backup.plist"] {
            let path = support.appendingPathComponent(name).path
            let bits = try unwrap(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber,
                                  "missing permissions for \(name)")
            try expect(bits.intValue & 0o077 == 0, "the mode of \(name) allows other local accounts to read it")
        }
    }
}
