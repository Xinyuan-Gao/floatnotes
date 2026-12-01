import AppKit

private final class RecordingDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var changedKeys: [String] = []
    private var beforeNextSet: (() -> Void)?

    var writes: [String] { lock.withLock { changedKeys } }

    override func set(_ value: Any?, forKey defaultName: String) {
        let beforeSet = lock.withLock {
            let next = beforeNextSet
            beforeNextSet = nil
            return next
        }
        beforeSet?()
        super.set(value, forKey: defaultName)
        lock.withLock { changedKeys.append(defaultName) }
    }

    override func removeObject(forKey defaultName: String) {
        super.removeObject(forKey: defaultName)
        lock.withLock { changedKeys.append(defaultName) }
    }

    func clearHistory() { lock.withLock { changedKeys.removeAll() } }

    func onNextSet(_ action: @escaping () -> Void) { lock.withLock { beforeNextSet = action } }
}

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(description: message) }
}

@main
struct VerifyFramePersistence {
    private static let original = NSRect(x: -125, y: 32, width: 480, height: 360)
    private static let moved = NSRect(x: 120, y: -64, width: 550, height: 330)
    private static let latest = NSRect(x: 220, y: 540, width: 580, height: 392)

    static func main() {
        do {
            try run("pending commits are readable for reopen; only latest reaches defaults", testLatestCommit)
            try run("new interaction pauses accepted geometry writes until it ends", testInteractionGate)
            try run("interaction admission waits for an already-running write", testInFlightCommit)
            try run("same frame is deduplicated before and after the queue drains", testDeduplication)
            try run("rename moves latest frame and permits reusing the old name", testRename)
            try run("chained renames supersede queued destination writes", testChainedRenames)
            try run("rename without a source frame clears a stale destination", testMissingFrame)
            try run("restored legacy frame strings keep existing validation", testLegacyFrame)
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run(
        _ name: String,
        _ test: (WindowFramePersistence, RecordingDefaults, DispatchQueue) throws -> Void
    ) throws {
        let suite = "xuanpage.wp01.frame-test.\(UUID().uuidString)"
        guard let defaults = RecordingDefaults(suiteName: suite) else {
            throw TestFailure(description: "Could not open isolated preferences domain")
        }
        let queue = DispatchQueue(label: suite)
        let store = WindowFramePersistence(defaults: defaults, queue: queue)
        defer {
            store.flush()
            defaults.removePersistentDomain(forName: suite)
        }
        do {
            try test(store, defaults, queue)
        } catch {
            throw TestFailure(description: "\(name): \(error)")
        }
        print("PASS \(name)")
    }

    private static func withQueueStopped(_ queue: DispatchQueue, _ test: () throws -> Void) rethrows {
        queue.suspend()
        defer { queue.resume() }
        try test()
    }

    private static func testLatestCommit(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        try withQueueStopped(queue) {
            store.save(moved, for: "a")
            store.save(latest, for: "a")
            store.save(original, for: "b")
            try expect(store.load(for: "a") == latest, "reopen did not see the last commit")
            try expect(store.load(for: "b") == original, "another note's pending frame was lost")
            try expect(defaults.writes.isEmpty, "the caller wrote to defaults before the storage queue resumed")
        }
        store.flush()
        try expect(defaults.string(forKey: "frame.a") == NSStringFromRect(latest), "newest frame was not persisted")
        try expect(defaults.string(forKey: "frame.b") == NSStringFromRect(original), "another note's frame was not persisted")
        try expect(defaults.writes == ["frame.a", "frame.b"], "a superseded version reached defaults")
    }

    private static func testDeduplication(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        withQueueStopped(queue) {
            store.save(moved, for: "a")
            store.save(moved, for: "a")
        }
        store.flush()
        store.save(moved, for: "a")
        store.flush()
        try expect(defaults.writes == ["frame.a"], "same geometry was saved more than once")
    }

    private static func testInteractionGate(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        withQueueStopped(queue) {
            store.save(moved, for: "a")
            store.beginInteraction()
        }
        defer { store.endInteraction() }
        store.flush()
        try expect(defaults.writes.isEmpty, "a preceding gesture's write started during the new interaction")
        store.save(latest, for: "a")
        try expect(store.load(for: "a") == latest, "the gate delayed the in-memory commit")
        store.flush()
        try expect(defaults.writes.isEmpty, "ending queue work bypassed the active interaction")
        store.endInteraction()
        store.flush()
        try expect(defaults.writes == ["frame.a"], "ending the interaction did not coalesce and drain the commits")
        try expect(defaults.string(forKey: "frame.a") == NSStringFromRect(latest), "the last gated commit was lost")
    }

    private static func testInFlightCommit(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        let setEntered = DispatchSemaphore(value: 0)
        let allowSetToFinish = DispatchSemaphore(value: 0)
        let interactionRequested = DispatchSemaphore(value: 0)
        let interactionAdmitted = DispatchSemaphore(value: 0)
        defaults.onNextSet {
            setEntered.signal()
            allowSetToFinish.wait()
        }
        defer {
            allowSetToFinish.signal()
            store.endInteraction()
        }
        store.save(moved, for: "a")
        try expect(setEntered.wait(timeout: .now() + 5) == .success, "test commit did not start")
        DispatchQueue.global().async {
            interactionRequested.signal()
            store.beginInteraction()
            interactionAdmitted.signal()
        }
        try expect(interactionRequested.wait(timeout: .now() + 5) == .success, "test interaction did not start")
        try expect(interactionAdmitted.wait(timeout: .now() + .milliseconds(60)) == .timedOut,
                   "interaction began while a previous mutation was still running")
        allowSetToFinish.signal()
        try expect(interactionAdmitted.wait(timeout: .now() + 5) == .success, "the interaction remained blocked")
        store.save(latest, for: "b")
        store.flush()
        try expect(defaults.writes == ["frame.a"], "a second mutation started in the active interaction")
        store.endInteraction()
        store.flush()
        try expect(defaults.writes == ["frame.a", "frame.b"], "the deferred mutation did not drain")
    }

    private static func testRename(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        defaults.set(NSStringFromRect(original), forKey: "frame.old")
        defaults.clearHistory()
        try withQueueStopped(queue) {
            store.save(moved, for: "old")
            store.move(from: "old", to: "new")
            try expect(store.load(for: "old") == nil, "legacy key remained visible in memory after rename")
            try expect(store.load(for: "new") == moved, "rename copied the persisted frame instead of the pending commit")
            store.save(latest, for: "old")
        }
        store.flush()
        try expect(defaults.string(forKey: "frame.new") == NSStringFromRect(moved), "renamed position was lost")
        try expect(defaults.string(forKey: "frame.old") == NSStringFromRect(latest), "queued rename overwrote the reused ID")
    }

    private static func testChainedRenames(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        try withQueueStopped(queue) {
            store.save(original, for: "a")
            store.save(moved, for: "b")
            store.move(from: "a", to: "b")
            store.move(from: "b", to: "c")
            try expect(store.load(for: "c") == original, "chained rename lost the original frame")
            try expect(store.load(for: "a") == nil && store.load(for: "b") == nil, "a previous ID was not cleared")
        }
        store.flush()
        try expect(defaults.string(forKey: "frame.c") == NSStringFromRect(original), "final rename was not persisted")
        try expect(defaults.string(forKey: "frame.a") == nil && defaults.string(forKey: "frame.b") == nil,
                   "queued writes recreated a previous ID")
    }

    private static func testMissingFrame(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        defaults.set(NSStringFromRect(original), forKey: "frame.new")
        try withQueueStopped(queue) {
            store.move(from: "old", to: "new")
            try expect(store.load(for: "new") == nil, "stale destination remained visible until disk write")
        }
        store.flush()
        try expect(defaults.string(forKey: "frame.new") == nil, "missing source did not clear the persisted destination")
    }

    private static func testLegacyFrame(
        _ store: WindowFramePersistence, _ defaults: RecordingDefaults, _ queue: DispatchQueue
    ) throws {
        defaults.set(NSStringFromRect(original), forKey: "frame.legacy")
        defaults.set("{{0, 0}, {100, 60}}", forKey: "frame.too-small")
        defaults.set("invalid", forKey: "frame.unreadable")
        try expect(store.load(for: "legacy") == original, "legacy frame did not load")
        try expect(store.load(for: "too-small") == nil, "legacy size guard changed")
        try expect(store.load(for: "unreadable") == nil, "malformed value was treated as geometry")
        store.move(from: "legacy", to: "legacy")
        store.flush()
        try expect(defaults.string(forKey: "frame.legacy") == NSStringFromRect(original), "same-ID move removed a frame")
    }
}
