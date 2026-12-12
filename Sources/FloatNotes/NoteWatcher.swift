import CoreServices
import AppKit

/// 监听笔记目录的外部改动（Obsidian / VS Code / Finder 改了文件 → 打开的窗口自动刷新）。
///
/// 关键难点是**避免自激**：本 App 自己落盘也会触发 FSEvents，
/// 所以 NoteStore 会记录「刚才是谁写的」，这里只对非自己写的事件作出反应。
final class NoteWatcher {
    static let attachmentsDidChange = Notification.Name("FloatNotesAttachmentsDidChange")

    private var stream: FSEventStreamRef?
    private let path: String
    private let queue = DispatchQueue(label: "com.xy.floatnotes.watcher")
    private let onWatcherQueue = DispatchSpecificKey<Bool>()
    private var debounce: DispatchWorkItem?
    private var pendingPaths: Set<String> = []
    private var onExternalChange: ((Set<String>) -> Void)?

    /// 自己写盘的静默期
    private let selfWriteGrace: TimeInterval = 2.0

    init(path: String) {
        self.path = Self.canonicalPath(path)
        queue.setSpecific(key: onWatcherQueue, value: true)
    }

    @discardableResult
    func start(onExternalChange: @escaping (Set<String>) -> Void) -> Bool {
        self.onExternalChange = onExternalChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<NoteWatcher>.fromOpaque(info).takeUnretainedValue()
            watcher.handle(paths: NoteWatcher.decodePaths(eventPaths, count: numEvents))
        }

        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)

        guard let stream = FSEventStreamCreate(
            nil, callback, &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.4,                       // 延迟：把连续写入合并
            flags
        ) else {
            NSLog("[NoteWatcher] FSEventStreamCreate 失败")
            return false
        }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        if !FSEventStreamStart(stream) {
            NSLog("[NoteWatcher] FSEventStreamStart 失败")
            stop()
            return false
        }
        return true
    }

    func stop() {
        onExternalChange = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        if DispatchQueue.getSpecific(key: onWatcherQueue) == true {
            clearPendingEvents()
        } else {
            queue.sync { clearPendingEvents() }
        }
    }

    deinit { stop() }

    private func clearPendingEvents() {
        debounce?.cancel()
        debounce = nil
        pendingPaths.removeAll()
    }

    // MARK: - 事件路径解码
    //
    // 没有设置 kFSEventStreamCreateFlagUseCFTypes 时，
    // eventPaths 是一个 C 数组 char*[numEvents]，必须按指针解引用，
    // 不能当成 NSArray（那样会直接段错误）。

    private static func decodePaths(_ raw: UnsafeMutableRawPointer, count: Int) -> [String] {
        guard count > 0 else { return [] }
        let cPaths = raw.assumingMemoryBound(to: UnsafeMutablePointer<CChar>?.self)
        var out: [String] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            if let p = cPaths[i] {
                out.append(String(cString: p))
            }
        }
        return out
    }

    // MARK: - 事件处理

    private func handle(paths: [String]) {
        // Root Markdown still drives editor reloads. Attachment-only changes
        // refresh library thumbnails without pretending an image is a note.
        let attachments = path + "/attachments"
        let normalizedPaths = paths.map { path in
            let parent = Self.canonicalPath((path as NSString).deletingLastPathComponent)
            return (parent as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        }
        let mdPaths = normalizedPaths.filter {
            if $0 == attachments || $0.hasPrefix(attachments + "/") { return true }
            guard $0.hasSuffix(".md") else { return false }
            let directory = ($0 as NSString).deletingLastPathComponent
            return directory == path || Self.canonicalPath(directory) == path
        }
        guard !mdPaths.isEmpty else { return }

        pendingPaths.formUnion(mdPaths)
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let pending = self.pendingPaths
            self.pendingPaths.removeAll()
            DispatchQueue.main.async { [weak self] in
                self?.reportExternalChanges(in: pending)
            }
        }
        debounce = work
        queue.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func reportExternalChanges(in paths: Set<String>) {
        guard let onExternalChange else { return }
        let store = NoteStore.shared
        let now = Date()
        let attachments = self.path + "/attachments"
        if paths.contains(where: { $0 == attachments || $0.hasPrefix(attachments + "/") }) {
            NotificationCenter.default.post(name: Self.attachmentsDidChange, object: self.path)
        }
        let ids = Set(paths.compactMap { path -> String? in
            guard path.hasSuffix(".md"), (path as NSString).deletingLastPathComponent == self.path else { return nil }
            let url = URL(fileURLWithPath: path)
            let id = url.deletingPathExtension().lastPathComponent
            if let written = store.lastSelfWrite(for: store.url(for: id).path),
               now.timeIntervalSince(written) <= selfWriteGrace,
               let saved = store.lastWrittenContent(id),
               let disk = try? String(contentsOf: url, encoding: .utf8), saved == disk {
                return nil
            }
            return id
        })
        if !ids.isEmpty { onExternalChange(ids) }
    }

    private static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
