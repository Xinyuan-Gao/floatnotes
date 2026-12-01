import AppKit

/// Serial writes to the existing frame.<id> defaults keys. A pending value, including
/// a deletion, takes precedence over defaults for reopen and rename operations.
final class WindowFramePersistence: @unchecked Sendable {
    private struct Revision {
        let number: UInt64
        let value: String?
    }

    private let defaults: UserDefaults
    private let queue: DispatchQueue
    private let stateLock = NSLock()
    private let writerLock = NSLock()
    private var pending: [String: Revision] = [:]
    private var nextRevision: UInt64 = 0
    private var isInteracting = false
    private var drainScheduled = false

    init(defaults: UserDefaults, queue: DispatchQueue = DispatchQueue(label: "floatnotes.window-frames")) {
        self.defaults = defaults
        self.queue = queue
    }

    func save(_ rect: NSRect, for id: String) {
        stateLock.withLock {
            if let encoded = value(for: id), NSRectFromString(encoded) == rect { return }
            revise(NSStringFromRect(rect), for: id)
            scheduleDrain()
        }
    }

    func load(for id: String) -> NSRect? {
        guard let encoded = stateLock.withLock({ value(for: id) }) else { return nil }
        let rect = NSRectFromString(encoded)
        return rect.width > 100 && rect.height > 60 ? rect : nil
    }

    func move(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        stateLock.withLock {
            let source = value(for: oldID)
            if value(for: newID) != source { revise(source, for: newID) }
            if source != nil { revise(nil, for: oldID) }
            scheduleDrain()
        }
    }

    /// Call at ownership acquisition, before moving or resizing a window. Mark the
    /// gate first, then wait for a defaults mutation that may already be in flight.
    func beginInteraction() {
        stateLock.withLock { isInteracting = true }
        writerLock.withLock {}
    }

    /// The owning gesture submits its final frame before opening the write gate.
    func endInteraction() {
        stateLock.withLock {
            isInteracting = false
            scheduleDrain()
        }
    }

    /// Normal quit ends any active interaction before draining accepted revisions.
    func flush() {
        queue.sync {}
    }

    // These helpers require stateLock. UserDefaults is thread safe; only writeNext
    // mutates frame preferences, on the serial queue and under writerLock.
    private func value(for id: String) -> String? {
        if let revision = pending[id] { return revision.value }
        return defaults.string(forKey: "frame.\(id)")
    }

    private func revise(_ value: String?, for id: String) {
        nextRevision += 1
        pending[id] = Revision(number: nextRevision, value: value)
    }

    private func scheduleDrain() {
        guard !drainScheduled, !isInteracting, !pending.isEmpty else { return }
        drainScheduled = true
        queue.async { [self] in
            while writeNext() {}
        }
    }

    private func writeNext() -> Bool {
        writerLock.withLock {
            let next: (key: String, value: Revision)? = stateLock.withLock {
                guard !isInteracting,
                      let next = pending.min(by: { $0.value.number < $1.value.number }) else {
                    drainScheduled = false
                    return nil
                }
                return next
            }
            guard let next else { return false }

            let key = "frame.\(next.key)"
            if defaults.string(forKey: key) != next.value.value {
                if let encoded = next.value.value {
                    defaults.set(encoded, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }

            stateLock.withLock {
                // A newer save can arrive while this revision is being persisted.
                if pending[next.key]?.number == next.value.number {
                    pending.removeValue(forKey: next.key)
                }
            }
            return true
        }
    }
}
