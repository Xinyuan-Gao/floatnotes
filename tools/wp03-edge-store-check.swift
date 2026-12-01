import Darwin
import Foundation

@main
enum EdgeStoreChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ condition: Bool, _ description: String) throws {
        if !condition { throw Failure(description: description) }
    }

    static func withStore(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wp03-edge-store-\(UUID())",
                                                                                 isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    static func item(_ library: UUID, _ note: UUID, display: String = "left-display",
                     position: Int = 0, label: String = "片段") -> EdgeTabItem {
        .init(libraryID: library, noteID: note, label: label, orderIndex: position, displayKey: display)
    }

    static func stamp(_ path: URL) throws -> String {
        var info = stat()
        guard lstat(path.path, &info) == 0 else { throw Failure(description: "cannot stat metadata") }
        let data = try Data(contentsOf: path)
        return "\(data.base64EncodedString())|\(info.st_ino)|\(info.st_mtimespec.tv_sec)|\(info.st_mtimespec.tv_nsec)"
    }

    static func main() {
        do {
            try run()
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    static func run() throws {
        let library = UUID()
        let otherLibrary = UUID()
        let sameNote = UUID()

        try withStore { location in
            let installed = EdgeTabStore(directory: location, legacyBallVisible: true)
            let hidden = EdgeTabStore(directory: location, legacyBallVisible: false)
            try check(installed.preferences.ballMode == .dockedTail, "old visible ball should join the tail")
            try check(hidden.preferences.ballMode == .hidden, "old hidden ball should stay hidden")
            try check(!FileManager.default.fileExists(atPath: location.path), "read and migration fallback should not write")
            var settings = installed.preferences
            settings.ballMode = .independent
            settings.lastVisibleBallMode = .independent
            settings.triggerMode = .clickOnly
            settings.compactTabs = true
            settings.pausedBundleIDs = ["sample.editor"]
            try check(try installed.setPreferences(settings), "explicit settings should commit")
            let reopened = EdgeTabStore(directory: location, legacyBallVisible: false)
            try check(reopened.preferences == settings, "stored settings must take precedence over legacy fallback")
            try check(!FileManager.default.fileExists(atPath: location.appendingPathComponent("Note.md").path),
                      "store must never create a Markdown file")
            print("PASS legacy ball visibility, explicit settings, reopen and read-only lazy migration")
        }

        try withStore { location in
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            let path = location.appendingPathComponent("edge-tabs.json")
            let legacy = Data(#"{"version":1,"items":[],"anchors":[],"preferences":{"ballMode":"independent","lastVisibleBallMode":"independent","triggerMode":"clickOnly","compactTabs":true,"pausedBundleIDs":["sample.editor"]}}"#.utf8)
            try legacy.write(to: path)
            let before = try stamp(path)
            let store = EdgeTabStore(directory: location, legacyBallVisible: false)
            try check(store.preferences.earStyle == .tornPaper && store.preferences.earPresentation == .verticalSpine
                      && store.preferences.ballMode == .independent
                      && store.preferences.compactTabs && store.preferences.triggerMode == .clickOnly
                      && store.preferences.pausedBundleIDs == ["sample.editor"], "legacy JSON keeps all preferences and defaults ear style")
            try check(try stamp(path) == before, "defaulting the new field during read does not replace metadata")
            var settings = store.preferences
            for style in EdgeEarStyle.allCases.reversed() {
                settings.earStyle = style
                try check(try store.setPreferences(settings), "explicit material change must commit")
                let roundTrip = EdgeTabStore(directory: location, legacyBallVisible: false)
                try check(roundTrip.preferences == settings, "material and older fields roundtrip together")
            }
            let complete = try stamp(path)
            try check(try !store.setPreferences(settings) && stamp(path) == complete, "identical style is a zero-write no-op")
            print("PASS legacy JSON without earStyle and all four materials roundtrip, unchanged material writes zero bytes")
        }

        try withStore { location in
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            let path = location.appendingPathComponent("edge-tabs.json")
            let wp10 = Data(#"{"version":1,"items":[],"anchors":[],"preferences":{"ballMode":"hidden","lastVisibleBallMode":"independent","triggerMode":"clickOnly","compactTabs":true,"pausedBundleIDs":["sample.editor"],"earStyle":"jadePlaque"}}"#.utf8)
            try wp10.write(to: path)
            let legacyStamp = try stamp(path)
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            try check(store.preferences.earStyle == .jadePlaque && store.preferences.earPresentation == .verticalSpine,
                      "WP10 material stays selected while missing shape defaults to the spine")
            try check(try stamp(path) == legacyStamp, "fallback from WP10 metadata must not write")
            var expected = store.preferences
            for material in EdgeEarStyle.allCases {
                expected.earStyle = material
                for presentation in EdgeEarPresentation.allCases {
                    expected.earPresentation = presentation
                    try check(try store.setPreferences(expected), "changes to the pair commit")
                    let reopened = EdgeTabStore(directory: location, legacyBallVisible: true)
                    try check(reopened.preferences == expected, "both dimensions and older preferences persist independently")
                }
            }
            let newStamp = try stamp(path)
            try check(try !store.setPreferences(expected) && stamp(path) == newStamp, "selecting an active shape writes zero bytes")
            print("PASS missing shape fallback and zero-write semantics, all 16 shape/material pairs roundtrip")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            let first = item(library, sameNote)
            let other = item(otherLibrary, sameNote, label: "另册")
            try check(try store.upsert(first), "install first tag")
            try check(try store.upsert(other), "install other-library tag")
            try check(store.items(in: library) == [first], "library listing must be scoped")
            try check(store.item(for: other.identity) == other, "resolve the distinct other-library tag")
            let reopened = EdgeTabStore(directory: location, legacyBallVisible: false)
            try check(reopened.item(for: first.identity) == first, "reopen stable identity after note path rename")
            try check(try reopened.remove(first.identity), "delete first tag after authoritative trash notification")
            try check(reopened.items(in: library).isEmpty && reopened.item(for: other.identity) == other,
                      "trash must leave other library's tag")
            let replacement = item(library, UUID(), label: first.label)
            try check(reopened.item(for: replacement.identity) == nil, "reused filename or label cannot inherit a tag")
            print("PASS stable identity key, cross-library isolation, authoritative deletion, and same-name reuse")
        }

        try withStore { location in
            let path = location.appendingPathComponent("edge-tabs.json")
            let own = "com.xy.floatnotes.fixture"
            let store = EdgeTabStore(directory: location, legacyBallVisible: true, ownBundleID: own)
            var bound = item(library, UUID())
            let raw = [" Com.Figma.Desktop ", "", "\tCOM.XY.FLOATNOTES.FIXTURE\n", "\nCOM.GOOGLE.CHROME\t",
                       "com.figma.desktop", " "]
            let canonical = ["com.figma.desktop", "com.google.chrome"]
            bound.boundAppBundleIDs = raw
            try check(try store.upsert(bound), "explicit binding must commit")
            let readback = EdgeTabStore(directory: location, legacyBallVisible: false, ownBundleID: own)
            try check(readback.item(for: bound.identity)?.boundAppBundleIDs == canonical,
                      "application bindings must trim, lowercase, exclude self and deduplicate in input order")

            var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
            var rows = legacy["items"] as! [[String: Any]]
            try check(rows[0]["boundAppBundleIDs"] as? [String] == canonical,
                      "stored bytes hold the canonical application list")
            rows[0]["boundAppBundleIDs"] = raw
            legacy["items"] = rows
            try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys]).write(to: path)
            let legacyDirtyBefore = try stamp(path)
            let readNoncanonical = EdgeTabStore(directory: location, legacyBallVisible: false, ownBundleID: own)
            try check(readNoncanonical.item(for: bound.identity)?.boundAppBundleIDs == canonical,
                      "a pre-WP08 row uses canonical bindings as soon as it is read")
            try check(try stamp(path) == legacyDirtyBefore, "reading noncanonical bindings never rewrites metadata")

            rows[0].removeValue(forKey: "boundAppBundleIDs")
            legacy["items"] = rows
            try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys]).write(to: path)
            let before = try stamp(path)
            let readLegacy = EdgeTabStore(directory: location, legacyBallVisible: false, ownBundleID: own)
            try check(readLegacy.item(for: bound.identity)?.boundAppBundleIDs == [],
                      "legacy item without binding must remain a global tag")
            try check(try stamp(path) == before, "legacy read must not rewrite metadata")
            print("PASS app binding normalization, self exclusion, canonical bytes and zero-write legacy readback")
        }

        try withStore { location in
            let path = location.appendingPathComponent("edge-tabs.json")
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            var row = item(library, UUID(), position: 4, label: "原标签")
            row.colorToken = .custom("#3C6699")
            _ = try store.upsert(row)
            let oldPosition = row
            try check(try store.updateBindings([" Com.Figma.Desktop "], for: row.identity, expectedTabID: row.tabID),
                      "a single App binding commits")
            row.boundAppBundleIDs = ["com.figma.desktop"]
            try check(EdgeTabStore(directory: location, legacyBallVisible: false).item(for: row.identity) == row,
                      "single App survives reopen and preserves label, color and placement")
            let singleBefore = try stamp(path)
            try check(try !store.updateBindings(["com.figma.desktop", "COM.FIGMA.DESKTOP"], for: row.identity,
                                                expectedTabID: row.tabID) && stamp(path) == singleBefore,
                      "same canonical binding is a zero-write no-op")
            try check(try store.updateBindings(["com.figma.desktop", "com.google.chrome"], for: row.identity,
                                              expectedTabID: row.tabID), "a second App appends in user order")
            var staged = oldPosition
            staged.orderIndex = 7
            try check(try store.updatePlacement(items: [staged]), "a staged placement still commits")
            row.boundAppBundleIDs = ["com.figma.desktop", "com.google.chrome"]
            row.orderIndex = 7
            try check(EdgeTabStore(directory: location, legacyBallVisible: false).item(for: row.identity) == row,
                      "placement from a stale snapshot cannot overwrite a newer binding")
            try check(try store.updateBindings([], for: row.identity, expectedTabID: row.tabID),
                      "clear binding restores global visibility")
            row.boundAppBundleIDs = []
            try check(EdgeTabStore(directory: location, legacyBallVisible: false).item(for: row.identity) == row,
                      "clearing returns to global after reopen")
            _ = try store.remove(row.identity)
            var replacement = row
            replacement.tabID = UUID()
            _ = try store.upsert(replacement)
            let replacementBefore = try stamp(path)
            do {
                _ = try store.updateBindings(["com.google.chrome"], for: row.identity, expectedTabID: row.tabID)
                throw Failure(description: "stale binding command could alter a replacement")
            } catch EdgeTabStore.StoreError.staleTab {
                try check(store.item(for: row.identity) == replacement, "stale command must leave the new tab alone")
                try check(try stamp(path) == replacementBefore, "stale binding command does not replace metadata")
            }
            print("PASS single and multiple App roundtrip, zero-write no-op, placement merge, clear and stale binding")
        }

        try withStore { location in
            let notes = location.appendingPathComponent("notes", isDirectory: true)
            let support = location.appendingPathComponent("appearance", isDirectory: true)
            let metadata = location.appendingPathComponent("edges", isDirectory: true)
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            let original = notes.appendingPathComponent("Before.md")
            let renamed = notes.appendingPathComponent("After.md")
            let body = Data("# App binding rename fixture\n".utf8)
            try body.write(to: original)
            let noteStore = NoteAppearanceStore(directory: support)
            guard let identity = try noteStore.identity(for: "Before", in: notes) else {
                throw Failure(description: "fixture did not acquire note identity")
            }
            let edges = EdgeTabStore(directory: metadata, legacyBallVisible: true)
            var bound = item(identity.libraryID, identity.noteID)
            bound.boundAppBundleIDs = ["com.figma.desktop", "com.google.chrome"]
            _ = try edges.upsert(bound)
            let action = EdgeTabItem(libraryID: identity.libraryID, noteID: UUID(), tabKind: .aiAction,
                                     label: bound.label, displayKey: bound.displayKey,
                                     aiAction: .init(preset: .translate))
            _ = try edges.upsert(action)
            let path = metadata.appendingPathComponent("edge-tabs.json")
            let before = try stamp(path)
            try FileManager.default.moveItem(at: original, to: renamed)
            try noteStore.noteRenamed(from: "Before", to: "After", in: notes)
            let after = NoteAppearanceStore(directory: support)
            try check(try after.identity(for: "After", in: notes) == identity,
                      "the application-owned rename must preserve the stable note identity")
            let reopened = EdgeTabStore(directory: metadata, legacyBallVisible: false)
            try check(reopened.item(for: identity) == bound,
                      "reopened renamed note keeps all binding IDs and the same tag")
            try check(reopened.item(for: action.identity) == action,
                      "renaming a note preserves an independently identified action with the same label")
            try check(try stamp(path) == before && Data(contentsOf: renamed) == body,
                      "identity rename does not rewrite binding metadata or Markdown")
            print("PASS real note rename preserves bindings, the independent action and Markdown bytes")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            let first = item(library, UUID(), position: 0)
            let second = item(library, UUID(), position: 1)
            _ = try store.upsert(first)
            _ = try store.upsert(second)
            let path = location.appendingPathComponent("edge-tabs.json")
            let before = try stamp(path)
            var staged = first
            staged.orderIndex = 1
            staged.preferredEdge = .left
            var anchor = DisplayAnchor(libraryID: library, displayKey: first.displayKey, normalizedY: 0.32)
            anchor.normalizedY = 0.76
            try check(try stamp(path) == before, "cancelling local staged values writes zero bytes")
            try check(store.anchor(libraryID: library, displayKey: first.displayKey) == nil,
                      "abandoned anchor must not appear")
            try check(try !store.upsert(first), "unchanged tab is a no-op")
            try check(try stamp(path) == before, "no-op update must not replace metadata inode")
            var changedAppearance = first
            changedAppearance.label = "留存"
            changedAppearance.colorToken = .custom("#C04060")
            _ = try store.upsert(changedAppearance)
            var stagedSecond = second
            stagedSecond.orderIndex = 0
            try check(try store.updatePlacement(anchor: anchor, items: [staged, stagedSecond]),
                      "placement should publish once after release")
            let expectedIDs = [second.tabID, first.tabID]
            try check(store.items(in: library).map(\.tabID) == expectedIDs, "order committed")
            let committed = store.item(for: first.identity)
            try check(committed?.label == "留存" && committed?.colorToken == .custom("#C04060"),
                      "placement must not copy stale appearance back")
            try check(committed?.preferredEdge == .left && store.anchor(libraryID: library, displayKey: first.displayKey) == anchor,
                      "edge and anchor persisted with the order")
            let restored = EdgeTabStore(directory: location, legacyBallVisible: false)
            try check(restored.items(in: library).map(\.tabID) == expectedIDs
                      && restored.anchor(libraryID: library, displayKey: first.displayKey) == anchor,
                      "reload should observe the committed batch together")
            print("PASS staging and cancellation zero writes, atomic reorder and anchor, component-wise merge")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            let first = item(library, UUID())
            let removed = item(library, UUID(), position: 1)
            _ = try store.upsert(first)
            _ = try store.upsert(removed)
            _ = try store.remove(removed.identity)
            let before = try stamp(location.appendingPathComponent("edge-tabs.json"))
            var stale = removed
            stale.orderIndex = 0
            var updated = first
            updated.orderIndex = 1
            let target = DisplayAnchor(libraryID: library, displayKey: first.displayKey)
            do {
                _ = try store.updatePlacement(anchor: target, items: [updated, stale])
                throw Failure(description: "stale item in layout batch should fail")
            } catch EdgeTabStore.StoreError.staleTab {
                try check(store.item(for: first.identity) == first, "partial batch must not apply")
                try check(store.anchor(libraryID: library, displayKey: first.displayKey) == nil, "stale batch must not write anchor")
                try check(try stamp(location.appendingPathComponent("edge-tabs.json")) == before, "stale batch must not write")
            }
            print("PASS stale staged placement rolls back entire atomic update")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: false)
            let seed = item(library, UUID(), label: "🌙")
            var action = EdgeTabItem(tabID: seed.tabID, libraryID: seed.libraryID, noteID: seed.noteID,
                tabKind: .aiAction, label: seed.label, colorToken: .custom("#2a80b4"),
                orderIndex: seed.orderIndex, displayKey: seed.displayKey,
                boundAppBundleIDs: [" Sample.Editor ", "SAMPLE.EDITOR", "   "],
                aiAction: .init(preset: .custom, customPrompt: "  Compare the examples.\n"))
            _ = try store.upsert(action)
            let restored = EdgeTabStore(directory: location, legacyBallVisible: true)
            let value = restored.item(for: seed.identity)
            try check(value?.tabKind == .aiAction && value?.boundAppBundleIDs == ["sample.editor"]
                      && value?.aiAction == .init(preset: .custom, customPrompt: "Compare the examples."),
                      "configured action and canonical bindings must roundtrip with a trimmed prompt")
            try check(value?.isAvailableInRail == true, "configured action is eligible for the rail")
            try check(value?.colorToken == .custom("#2A80B4"), "custom RGB is canonical")
            try check(EdgeTabItem.defaultLabel(for: "单") == "单页" && EdgeTabItem.defaultLabel(for: "🌙") == "🌙"
                      && EdgeTabItem.defaultLabel(for: "第三章访谈走查") == "第三章访", "default edits need a valid short label")
            let before = try stamp(location.appendingPathComponent("edge-tabs.json"))
            do {
                _ = try store.upsert(item(library, UUID(), label: "这五个汉字"))
                throw Failure(description: "invalid short label accepted")
            } catch EdgeTabStore.StoreError.invalidValue {
                try check(try stamp(location.appendingPathComponent("edge-tabs.json")) == before, "invalid value must not write")
            }
            try check(try !restored.remove(action.identity) && stamp(location.appendingPathComponent("edge-tabs.json")) == before,
                      "a note trash event must never remove an AI action, even on UUID collision")
            do {
                _ = try restored.upsert(seed)
                throw Failure(description: "note install replaced the action identity")
            } catch EdgeTabStore.StoreError.invalidValue {
                try check(restored.item(for: action.identity) == value, "conflicting note install preserves action")
            }
            for invalid: EdgeAIActionConfig? in [nil, .init(preset: .custom, customPrompt: "\n "),
                                                  .init(preset: .translate, customPrompt: String(repeating: "a", count: 16_385))] {
                action.aiAction = invalid
                do {
                    _ = try restored.upsert(action)
                    throw Failure(description: "invalid or unconfigured AI action accepted")
                } catch EdgeTabStore.StoreError.invalidValue {
                    try check(try stamp(location.appendingPathComponent("edge-tabs.json")) == before,
                              "invalid action does not rewrite metadata")
                }
            }
            do {
                _ = try restored.removeAIAction(action.identity, expectedTabID: UUID())
                throw Failure(description: "stale action removal accepted")
            } catch EdgeTabStore.StoreError.staleTab {
                try check(restored.item(for: action.identity) == value && stamp(location.appendingPathComponent("edge-tabs.json")) == before,
                          "stale action removal preserves the current item and metadata")
            }
            try check(try restored.removeAIAction(action.identity, expectedTabID: action.tabID)
                      && restored.item(for: action.identity) == nil, "explicit action removal uses its own stable tab ID")
            print("PASS action validation, prompt and bindings roundtrip, note collision protection and stale-aware removal")
        }

        try withStore { location in
            let path = location.appendingPathComponent("edge-tabs.json")
            let note = item(library, UUID(), position: 0)
            let other = item(library, UUID(), position: 1)
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            _ = try store.upsert(note)
            _ = try store.upsert(other)
            var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
            var entries = legacy["items"] as! [[String: Any]]
            try check(entries.allSatisfy { $0["aiAction"] == nil }, "note records keep the old JSON shape")
            entries[1]["tabKind"] = "aiAction"
            legacy["items"] = entries
            try JSONSerialization.data(withJSONObject: legacy, options: [.sortedKeys]).write(to: path)
            let before = try stamp(path)
            let read = EdgeTabStore(directory: location, legacyBallVisible: false)
            let inert = read.item(for: other.identity)
            try check(read.item(for: note.identity) == note
                      && inert?.tabKind == .aiAction && inert?.aiAction == nil && inert?.isAvailableInRail == false,
                      "legacy notes are unchanged and reserved unconfigured actions stay inert")
            try check(try stamp(path) == before, "reading legacy records leaves inode, content and mtime untouched")
            try check(try read.remove(note.identity) && read.item(for: other.identity) == inert,
                      "deleting the note preserves the independent legacy action")
            let reopened = EdgeTabStore(directory: location, legacyBallVisible: false)
            try check(reopened.item(for: other.identity) == inert, "editing around inert rows preserves their data on reopen")
            print("PASS missing aiAction field zero-write migration and inert legacy action preservation")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            let first = item(library, UUID())
            _ = try store.upsert(first)
            let path = location.appendingPathComponent("edge-tabs.json")
            var info = stat()
            try check(lstat(path.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "private permissions")
            let malformed = Data("{\"version\":9999}".utf8)
            try malformed.write(to: path)
            let unsupported = EdgeTabStore(directory: location, legacyBallVisible: false)
            do {
                _ = try unsupported.upsert(item(library, UUID()))
                throw Failure(description: "metadata from an unknown version was blindly replaced")
            } catch is Failure {
                throw Failure(description: "metadata from an unknown version was blindly replaced")
            } catch {
                try check(try Data(contentsOf: path) == malformed, "preserve unknown or malformed metadata bytes")
            }
            print("PASS owner-only atomic metadata and unsupported versions preserved")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            let first = item(library, sameNote)
            let second = item(otherLibrary, sameNote)
            _ = try store.upsert(first)
            _ = try store.upsert(second)
            let primary = DisplayAnchor(libraryID: library, displayKey: first.displayKey, normalizedY: 0.25)
            let secondary = DisplayAnchor(libraryID: otherLibrary, displayKey: first.displayKey, normalizedY: 0.75)
            _ = try store.updatePlacement(anchor: primary, items: [])
            _ = try store.updatePlacement(anchor: secondary, items: [])
            _ = try store.setPreferences(.init(ballMode: .independent, triggerMode: .clickOnly))
            _ = try store.setPreferences(.init(ballMode: .hidden, triggerMode: .clickOnly))
            let reopened = EdgeTabStore(directory: location, legacyBallVisible: true)
            try check(reopened.preferences.lastVisibleBallMode == .independent, "hiding should retain the last visible style")
            let firstAnchor = reopened.anchor(libraryID: library, displayKey: first.displayKey)
            let otherAnchor = reopened.anchor(libraryID: otherLibrary, displayKey: first.displayKey)
            try check(firstAnchor?.normalizedY == 0.25 && otherAnchor?.normalizedY == 0.75,
                      "a display key can have independent placement in two libraries")
            try check(firstAnchor?.triggerMode == .clickOnly && otherAnchor?.ballMode == .hidden
                      && otherAnchor?.updatedAt == secondary.updatedAt,
                      "global preference changes should mirror modes without changing placement timestamp")
            var edited = first
            edited.orderIndex = 10
            let path = location.appendingPathComponent("edge-tabs.json")
            let before = try stamp(path)
            do {
                _ = try store.updatePlacement(items: [edited, second])
                throw Failure(description: "accepted mixed-library batch")
            } catch EdgeTabStore.StoreError.invalidValue {
                try check(try stamp(path) == before, "mixed-library operation must not write")
            }
            print("PASS independent library anchors, mirrored modes, and last-visible ball migration")
        }

        try withStore { location in
            let store = EdgeTabStore(directory: location, legacyBallVisible: true)
            let path = location.appendingPathComponent("edge-tabs.json", isDirectory: true)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            let entry = item(library, UUID())
            do {
                _ = try store.upsert(entry)
                throw Failure(description: "published state despite obstruction")
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
                try check(store.item(for: entry.identity) == nil, "failed write must stay out of memory")
                let remaining = try FileManager.default.contentsOfDirectory(atPath: location.path)
                try check(remaining == ["edge-tabs.json"], "temporary output must be cleared on failure")
            }
            try FileManager.default.removeItem(at: path)
            try check(try store.upsert(entry), "same operation can retry after filesystem recovery")
            try check(store.item(for: entry.identity) == entry, "successful retry publishes")
            print("PASS failed atomic replacement stays out of memory and retries cleanly")
        }
    }
}
