import AppKit
import Darwin

/// 极简笔记存储：以当前目录里的 Markdown 为唯一真源。
/// 写盘采用「临时文件 + 原子替换」，避免崩溃写坏文件。
final class NoteStore {

    static let shared = NoteStore()
    static let didChange = Notification.Name("FloatNotesStoreDidChange")
    static let appearanceDidChange = Notification.Name("FloatNotesNoteAppearanceDidChange")

    private var directory: URL
    private let directoryLock = NSLock()
    var root: URL { directoryLock.withLock { directory } }
    var attachmentsDir: URL { root.appendingPathComponent("attachments", isDirectory: true) }

    /// 隔离验收可以覆盖默认路径，并在测试目录间正常切换。
    static let defaultRoot: URL = {
        if let path = ProcessInfo.processInfo.environment["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"],
           !path.isEmpty {
            return normalizedDirectory(URL(fileURLWithPath: path, isDirectory: true))
        }
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let legacy = docs.appendingPathComponent("悬浮笔记", isDirectory: true)
        var isDirectory = ObjCBool(false)
        // 更名后继续使用现有笔记目录。仅在没有旧目录时使用新名称。
        if fm.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return normalizedDirectory(legacy)
        }
        return normalizedDirectory(docs.appendingPathComponent("悬页", isDirectory: true))
    }()
    private struct PendingEdit {
        var text: String
        let baseline: ReversibleOperation.Snapshot?
    }
    private var dirty: [String: PendingEdit] = [:]
    private var editorBaselines: [String: ReversibleOperation.Snapshot] = [:]
    private var conflictIDs: [String: UUID] = [:]
    private var attachmentUploads: Set<String> = []
    var onConflict: ((NoteWriteConflict) -> Void)?

    private var flushTimer: Timer?
    private let debounce: TimeInterval = 0.4
    private let framePersistence = WindowFramePersistence(defaults: .standard)
    private let appearanceStore = NoteAppearanceStore(directory: NoteAppearanceStore.privateDirectory())

    /// 落盘失败时回调（App 层接上提示条）。界面还没准备好就先攒着。
    var onWriteError: ((String) -> Void)?
    static var pendingWriteError: String?

    private init() {
        directory = Settings.shared.notesDirectoryPath.map {
            Self.normalizedDirectory(URL(fileURLWithPath: $0, isDirectory: true))
        } ?? Self.defaultRoot
        if directory == Self.defaultRoot {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try? FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: false)
        let defaults = UserDefaults.standard
        let legacy = Bundle.main.bundleIdentifier.map { defaults.persistentDomain(forName: $0) ?? [:] }
            ?? defaults.dictionaryRepresentation()
        activateAppearance(in: directory, migrating: legacy)
    }

    enum DirectoryChangeError: LocalizedError {
        case unavailable(URL)
        case unwritable(URL)
        case busy
        case unsaved
        case watchingFailed(URL)

        var errorDescription: String? {
            switch self {
            case .unavailable(let url): return L10n.text("文件夹不存在或不可访问：\(url.path)")
            case .unwritable(let url): return L10n.text("没有写入文件夹的权限，或文件夹无法使用：\(url.path)")
            case .busy: return L10n.text("正在处理笔记，请稍后再切换存储位置。")
            case .unsaved: return L10n.text("有笔记尚未保存。请检查当前目录的权限或可用空间后重试。")
            case .watchingFailed(let url): return L10n.text("无法监听所选文件夹的变动：\(url.path)")
            }
        }
    }

    private static func normalizedDirectory(_ url: URL) -> URL {
        URL(fileURLWithPath: url.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
    }

    static func prepareDirectory(_ requested: URL?) throws -> URL {
        let fm = FileManager.default
        let target = requested.map(normalizedDirectory) ?? defaultRoot
        if requested == nil {
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } catch {
                throw DirectoryChangeError.unwritable(target)
            }
        }
        var isDirectory = ObjCBool(false)
        guard fm.fileExists(atPath: target.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DirectoryChangeError.unavailable(target)
        }
        guard fm.isWritableFile(atPath: target.path) else { throw DirectoryChangeError.unwritable(target) }

        let attachments = target.appendingPathComponent("attachments", isDirectory: true)
        do {
            if !fm.fileExists(atPath: attachments.path) {
                try fm.createDirectory(at: attachments, withIntermediateDirectories: false)
            }
            let attributes = try fm.attributesOfItem(atPath: attachments.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  fm.isWritableFile(atPath: attachments.path) else {
                throw DirectoryChangeError.unwritable(attachments)
            }
        } catch {
            throw DirectoryChangeError.unwritable(attachments)
        }
        return target
    }

    /// 只在所有笔记成功写入并关闭后切换。旧目录的计时器和自写记录一并废弃。
    func activateDirectory(_ target: URL) {
        precondition(dirty.isEmpty)
        flushTimer?.invalidate()
        flushTimer = nil
        dirty.removeAll()
        editorBaselines.removeAll()
        conflictIDs.removeAll()
        attachmentUploads.removeAll()
        lastWritten.removeAll()
        selfWrites.removeAll()
        directoryLock.withLock { directory = target }
        activateAppearance(in: target)
    }

    // MARK: - 单篇外观的私有身份

    func appearanceLibraryID(create: Bool = false) -> UUID? {
        try? appearanceStore.libraryIdentity(in: root, create: create)
    }

    func reconcileExistingAppearanceIDs(_ ids: Set<String>) {
        let directory = root
        for id in ids { try? appearanceStore.reconcileExistingFilename(id, in: directory) }
    }

    func appearanceIdentity(for filenameID: String) -> NoteAppearanceIdentity? {
        try? appearanceStore.identity(for: filenameID, in: root)
    }

    func resolveAppearanceIdentity(_ identity: NoteAppearanceIdentity) -> String? {
        try? appearanceStore.resolve(identity, in: root)
    }

    func appearanceOverrides(for identity: NoteAppearanceIdentity) -> NoteAppearanceOverrides? {
        try? appearanceStore.overrides(for: identity, in: root)
    }

    func setAppearanceOverrides(_ overrides: NoteAppearanceOverrides, for identity: NoteAppearanceIdentity) throws {
        if try appearanceStore.set(overrides, for: identity, in: root) {
            NotificationCenter.default.post(name: Self.appearanceDidChange, object: identity)
        }
    }

    private func activateAppearance(in directory: URL, migrating legacy: [String: Any]? = nil) {
        do { try appearanceStore.activate(directory, migrating: legacy) }
        catch { NSLog("[NoteAppearance] Could not open appearance metadata (error %ld)", (error as NSError).code) }
    }

    // MARK: - 附件（粘贴的图片）

    /// 写入一张附件图片，返回文件名（供编辑器拼成 floatnotes://media/<名>）
    func saveAttachment(data: Data, preferredName: String?, mime: String?) -> String? {
        let ext = Self.extForMime(mime) ?? Self.extForName(preferredName) ?? "png"
        let name = "\(UUID().uuidString).\(ext)"
        let dest = attachmentsDir.appendingPathComponent(name)
        do {
            try data.write(to: dest, options: .atomic)
            attachmentUploads.insert(name)
            return name
        } catch {
            NSLog("[NoteStore] 附件写入失败: \(error)")
            return nil
        }
    }

    /// 附件目录里现有的文件名集合（自检用来精确清理自己产生的那几个）
    func attachmentNames() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(
            at: attachmentsDir, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]))?.map(\.lastPathComponent) ?? []
        return Set(names)
    }

    /// 附件目录里现有多少个文件（自检用）
    func attachmentCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(
            at: attachmentsDir, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]))?.count ?? 0
    }

    /// 删除一个附件文件（自检清理用）
    func deleteAttachment(_ filename: String) {
        let target = attachmentsDir.appendingPathComponent(filename).standardizedFileURL
        guard target.deletingLastPathComponent() == attachmentsDir.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: target)
    }

    private static func extForMime(_ mime: String?) -> String? {
        guard let mime else { return nil }
        switch mime.lowercased() {
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic": return "heic"
        case "image/tiff": return "tiff"
        default: return nil
        }
    }

    private static func extForName(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let e = (name as NSString).pathExtension
        return e.isEmpty ? nil : e.lowercased()
    }

    // MARK: - 会话恢复
    //
    // 记住"退出时开着哪些笔记"，下次启动原样恢复。

    private let sessionKey = "session.openNotes"

    var openNoteIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: sessionKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: sessionKey) }
    }

    func rememberOpenNotes(_ ids: [String]) {
        openNoteIDs = ids
    }

    /// 上次会话里还存在的笔记（文件被手动删掉的自动跳过）
    func restorableNotes() -> [String] {
        openNoteIDs.filter { FileManager.default.fileExists(atPath: url(for: $0).path) }
    }

    // MARK: - 今日笔记用：确保存在 / 追加

    /// 若笔记文件不存在则创建（带一级标题），返回是否新建
    @discardableResult
    func ensureNote(_ id: String) -> Bool {
        let url = url(for: id)
        if FileManager.default.fileExists(atPath: url.path) { return false }
        return writeNow(id, "# \(id)\n\n", expected: .init(data: nil, version: nil))
    }

    /// 建一个**空**笔记文件（新建笔记用），返回是否新建。
    ///
    /// 和 ensureNote 的区别很关键：ensureNote 会写一行 `# 标题`，
    /// 编辑器载入后光标停在那行标题里，用户一开口打字就接在标题后面，
    /// 标题被写成「笔记-20260919-101722今天开会讨论…」。空文件则是干净的一段。
    @discardableResult
    func touchNote(_ id: String) -> Bool {
        let url = url(for: id)
        if FileManager.default.fileExists(atPath: url.path) { return false }
        return writeNow(id, "", expected: .init(data: nil, version: nil))
    }

    /// 追加内容到笔记末尾。用于「静默存入今日笔记」与归档。
    /// 以「未落盘的输入（如果有）优先，否则磁盘内容」为基础，避免丢字。
    @discardableResult
    func appendText(_ text: String, to id: String) -> Bool {
        let expected = dirty[id] == nil ? (try? aiSnapshot(id)) : dirty[id]?.baseline
        guard let expected else { return false }
        guard let existing = try? LibraryOperations.markdown(expected) else { return false }
        var base = dirty[id]?.text ?? existing

        if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            base = "# \(id)\n\n"
        }
        if !base.hasSuffix("\n") { base += "\n" }

        let merged = base + "\n" + text
        guard writeNow(id, merged, expected: expected) else { return false }
        dirty.removeValue(forKey: id)
        return true
    }

    // MARK: - 改名和删除

    enum FileChangeError: LocalizedError {
        case invalidName
        case exists(String)
        case missing(String)
        case unsaved(String)
        case busy(String)
        case directoryChanged

        var errorDescription: String? {
            switch self {
            case .invalidName: return L10n.text("名称不能为空、以点开头，或包含 /、\\、..、冒号等非法字符。")
            case .exists(let id): return L10n.text("已存在名为「\(id)」的笔记，请换个名称。")
            case .missing(let id): return L10n.text("找不到「\(id)」的笔记文件。")
            case .unsaved(let id): return L10n.text("「\(id)」的最新内容尚未保存，请重试。")
            case .busy(let id): return L10n.text("「\(id)」正在处理文件操作，请稍后重试。")
            case .directoryChanged: return L10n.text("笔记存储目录已更改，请取消后重新操作。")
            }
        }
    }

    func validatedRenameID(_ name: String) throws -> String {
        let id = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidCharacters = CharacterSet.controlCharacters
            .union(CharacterSet(charactersIn: "/:\\"))
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains(".."),
              id.rangeOfCharacter(from: invalidCharacters) == nil else {
            throw FileChangeError.invalidName
        }
        return id
    }

    @discardableResult
    func rename(_ oldID: String, to name: String) throws -> String {
        let newID = try validatedRenameID(name)
        let source = try existingNoteURL(for: oldID)
        guard oldID != newID else { return oldID }
        guard !hasPendingWrite(newID) else { throw FileChangeError.exists(newID) }
        guard flushPendingWrite(for: oldID) else { throw FileChangeError.unsaved(oldID) }

        let target = url(for: newID)
        // 在同一目录内原子改名，允许仅调整大小写，且目的文件即便刚被同步创建也不会被覆盖。
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw FileChangeError.exists(newID) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSFilePathErrorKey: target.path])
        }

        Settings.shared.migrateNoteAppearance(from: oldID, to: newID)
        do { try appearanceStore.noteRenamed(from: oldID, to: newID, in: target.deletingLastPathComponent()) }
        catch { NSLog("[NoteAppearance] Could not update renamed note identity (error %ld)", (error as NSError).code) }
        framePersistence.move(from: oldID, to: newID)
        openNoteIDs = openNoteIDs.map { $0 == oldID ? newID : $0 }
        lastWritten[newID] = lastWritten.removeValue(forKey: oldID)
        editorBaselines.removeValue(forKey: oldID)
        if let current = try? aiSnapshot(newID) { editorBaselines[newID] = current }
        conflictIDs.removeValue(forKey: oldID)
        let now = Date()
        selfWrites[source.path] = now
        selfWrites[target.path] = now
        notifyChanged()
        return newID
    }

    func moveToTrash(_ id: String, undoBatch: UUID? = nil) throws {
        let target = try existingNoteURL(for: id)
        let directoryIdentity = appearanceIdentity(for: id)
        let wasDirectoryPinned = directoryIdentity.map { (try? NoteLibraryPinStore.shared.all().contains($0)) == true } ?? false
        let edgeIdentity = EdgeTabs.shared.isStarted ? appearanceIdentity(for: id) : nil
        guard flushPendingWrite(for: id) else { throw FileChangeError.unsaved(id) }
        let snapshot = try aiSnapshot(id)
        guard let bytes = snapshot.data, let library = appearanceLibraryID(create: true) else { throw FileChangeError.missing(id) }
        let record = try LibraryOperations.shared.commit(.init(libraryID: library, kind: .trash,
            title: "移入废纸篓 · " + id,
            changes: [.init(target: .note(id), before: bytes, after: nil, expectedVersion: snapshot.version)],
            attachmentReferences: DraftAttachmentReferences.inMarkdown(String(decoding: bytes, as: UTF8.self))))
        LibraryDeletionUndo.shared.record(record, filename: id, identity: directoryIdentity, wasPinned: wasDirectoryPinned, batchID: undoBatch)
        // Keep the established Finder restore path as an additional recovery copy.
        // The WAL is authoritative even if Finder Trash is unavailable for this volume.
        LibraryOperations.shared.offerFinderTrashCopy(bytes, filename: target.lastPathComponent)
        if let edgeIdentity { EdgeTabs.shared.noteTrashed(edgeIdentity) }
        lastWritten.removeValue(forKey: id)
        editorBaselines.removeValue(forKey: id)
        openNoteIDs = openNoteIDs.filter { $0 != id }
        notifyChanged()
    }

    private func existingNoteURL(for id: String) throws -> URL {
        let file = url(for: id)
        guard !id.isEmpty, !id.contains("/"), !id.contains("\0"),
              let value = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              value.isRegularFile == true, value.isSymbolicLink != true else {
            throw FileChangeError.missing(id)
        }
        return file
    }

    func delete(_ id: String) {
        dirty.removeValue(forKey: id)
        editorBaselines.removeValue(forKey: id)
        conflictIDs.removeValue(forKey: id)
        let edgeIdentity = EdgeTabs.shared.isStarted ? appearanceIdentity(for: id) : nil
        if (try? FileManager.default.removeItem(at: url(for: id))) != nil {
            if let edgeIdentity { EdgeTabs.shared.noteTrashed(edgeIdentity) }
            notifyChanged()
        }
    }

    func notifyChanged() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: - 图片路径的两种形态
    //
    // 编辑器里图片用的是自定义 scheme：floatnotes://media/<文件名>
    //   —— 只有本 App 在跑的时候才解析得了。
    // 但写进 .md 的必须是**相对路径** attachments/<文件名>，
    //   —— 这样 Obsidian / VS Code / 任何 Markdown 编辑器都能显示，
    //      笔记换台机器、发给别人也不会丢图。
    //
    // 之前直接把 floatnotes:// 写进了 md：在本 App 里自测一切正常，
    // 但用别的编辑器打开就是死链，看着像「图片没保存」。

    static func toDiskForm(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: "floatnotes://media/", with: "attachments/")
    }

    static func toEditorForm(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: "attachments/", with: "floatnotes://media/")
    }

    // MARK: - 读

    func load(_ id: String) -> String {
        let url = root.appendingPathComponent(id).appendingPathExtension("md")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func aiSnapshot(_ id: String) throws -> ReversibleOperation.Snapshot {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains("\0") else {
            throw FileChangeError.invalidName
        }
        return try ReversibleOperationStore.snapshot(at: url(for: id))
    }

    func loadForEditor(_ id: String) -> String {
        guard let baseline = try? aiSnapshot(id), let value = try? LibraryOperations.markdown(baseline) else {
            editorBaselines.removeValue(forKey: id)
            return ""
        }
        editorBaselines[id] = baseline
        return value
    }

    func editorMatchesDisk(_ id: String) -> Bool {
        guard let seen = editorBaselines[id], let disk = try? aiSnapshot(id) else { return false }
        return seen == disk
    }

    func publishWithAppearance(at url: URL, staged: URL, publish: () throws -> Void) throws {
        try appearanceStore.preservingNoteIdentity(at: url, staged: staged, publish: publish)
    }

    func reconcilePublishedNote(_ url: URL, _ displaced: URL) throws {
        try appearanceStore.reconcilePublishedNote(at: url, displaced: displaced)
    }

    func invalidateAfterOperation(_ ids: Set<String>) {
        for id in ids {
            editorBaselines.removeValue(forKey: id)
            lastWritten.removeValue(forKey: id)
            if let value = try? aiSnapshot(id) { editorBaselines[id] = value }
        }
        notifyChanged()
    }

    var pendingMarkdown: [String] { dirty.values.map(\.text) }
    func pendingMarkdown(for id: String) -> String? { dirty[id]?.text }
    var sessionAttachmentNames: Set<String> { attachmentUploads }

    func url(for id: String) -> URL {
        root.appendingPathComponent(id).appendingPathExtension("md")
    }

    /// 最近修改的若干条笔记（按 mtime 倒序）
    func recent(limit: Int = 8) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }

        return items
            .filter { $0.pathExtension == "md" }
            .compactMap { u -> (String, Date)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true else { return nil }
                return (u.deletingPathExtension().lastPathComponent,
                        v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    // MARK: - 自写记录（供 FSEvents 去重）
    //
    // 本 App 自己落盘也会触发文件事件；记下「刚才是谁写的」，
    // 监听器据此忽略自己造成的变化，避免自激循环。

    private var selfWrites: [String: Date] = [:]
    private var lastWritten: [String: String] = [:]

    func lastSelfWrite(for path: String) -> Date? {
        selfWrites[path]
    }

    /// 是否还有防抖窗口内没落盘的输入
    func hasPendingWrite(_ id: String) -> Bool {
        dirty[id] != nil
    }

    /// 本 App 最后一次写入某个笔记的内容（用于判断磁盘上的变化是不是外部改的）
    func lastWrittenContent(_ id: String) -> String? {
        lastWritten[id]
    }

    // MARK: - 全量读取（搜索 / 附件回收用）

    func allNoteIDs() -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }
        return items
            .filter { $0.pathExtension == "md" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    /// 按修改时间倒序返回 (id, 内容)
    func allNotes() -> [(id: String, content: String, modified: Date)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }

        return items
            .filter { $0.pathExtension == "md" }
            .compactMap { u -> (String, String, Date)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true,
                      let text = try? String(contentsOf: u, encoding: .utf8) else { return nil }
                return (u.deletingPathExtension().lastPathComponent, text,
                        v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.2 > $1.2 }
    }

    // MARK: - 写（防抖）

    func scheduleSave(_ id: String, markdown: String) {
        let text = Self.toDiskForm(markdown)
        if var pending = dirty[id] {
            pending.text = text
            dirty[id] = pending
        } else {
            let baseline = editorBaselines[id] ?? (try? aiSnapshot(id))
            dirty[id] = PendingEdit(text: text, baseline: baseline)
        }
        flushTimer?.invalidate()
        flushTimer = Timer.scheduledTimer(withTimeInterval: debounce, repeats: false) { [weak self] _ in
            self?.flush()
        }
    }

    func flush() {
        // ★ 写失败的内容必须留在 dirty 里。
        //   之前是无条件 removeAll()：只要写失败一次，用户刚打的字就
        //   彻底没了 —— 界面上没提示，重试也不会再写第二次。
        for id in Array(dirty.keys) { flushPendingWrite(for: id) }
    }

    @discardableResult
    func flushPendingWrite(for id: String) -> Bool {
        guard let pending = dirty[id] else { return true }
        guard let expected = pending.baseline else {
            reportWriteFailure(id: id, error: CocoaError(.fileReadCorruptFile))
            return false
        }
        guard writeNow(id, pending.text, expected: expected) else { return false }
        dirty.removeValue(forKey: id)
        conflictIDs.removeValue(forKey: id)
        return true
    }

    /// 还有多少篇没成功落盘（自检 / 诊断用）
    var pendingWriteCount: Int { dirty.count }

    /// CAS validates both the observed file version and bytes against the staged edit.
    @discardableResult
    private func writeNow(_ id: String, _ text: String, expected: ReversibleOperation.Snapshot) -> Bool {
        let dest = url(for: id)
        let bytes = Data(text.utf8)
        do {
            try LibraryOperations.shared.checkWritableNote(id, in: self)
            try ReversibleOperationStore.publish(data: bytes, to: dest, expecting: expected,
                                                  preserveIdentity: publishWithAppearance)
            selfWrites[dest.path] = Date()
            lastWritten[id] = text
            attachmentUploads.subtract(DraftAttachmentReferences.inMarkdown(text))
            if let snapshot = try? aiSnapshot(id) { editorBaselines[id] = snapshot }
            notifyChanged()
            return true
        } catch {
            if let current = try? aiSnapshot(id), current != expected {
                preserveConflict(id, baseline: expected.data, local: bytes, external: current.data)
            } else {
                NSLog("[NoteStore] write failed (%ld)", (error as NSError).code)
                reportWriteFailure(id: id, error: error)
            }
            return false
        }
    }

    private func preserveConflict(_ id: String, baseline: Data?, local: Data, external: Data?) {
        guard let library = appearanceLibraryID(create: true) else {
            reportWriteFailure(id: id, error: CocoaError(.fileLocking))
            return
        }
        let old = conflictIDs[id]
        let value = NoteWriteConflict(id: old ?? UUID(), libraryID: library, noteID: id,
                                      before: baseline, local: local, external: external, updatedAt: Date())
        do {
            try LibraryOperations.shared.recovery.save(value)
            conflictIDs[id] = value.id
            if old == nil { onConflict?(value) }
        } catch {
            reportWriteFailure(id: id, error: error)
        }
    }

    func resolveConflict(_ value: NoteWriteConflict) {
        guard appearanceLibraryID() == value.libraryID, conflictIDs[value.noteID] == value.id,
              dirty[value.noteID].map({ Data($0.text.utf8) }) == value.local else { return }
        conflictIDs.removeValue(forKey: value.noteID)
        dirty.removeValue(forKey: value.noteID)
    }

    /// 落盘失败时必须让人看见。
    ///
    /// 之前只写 NSLog：用户那边表现为「打了一堆字，文件却没出现」，
    /// 而且完全没有任何提示，只能怀疑是自己没保存 —— 排查时根本无从下手。
    /// 现在把原因回抛给界面，同时也把失败的那篇内容留在内存里，
    /// 万一只是暂时写不进去（比如权限弹窗还没点），下次 flush 还能补上。
    private func reportWriteFailure(id: String, error: Error) {
        let ns = error as NSError
        var hint = "「\(id)」保存失败"
        switch ns.code {
        case NSFileWriteNoPermissionError:
            hint += "：没有写入权限，请检查「系统设置 › 隐私与安全性 › 文件与文件夹」"
        case NSFileWriteOutOfSpaceError:
            hint += "：磁盘空间不足"
        case NSFileNoSuchFileError:
            hint += "：笔记目录不存在或已被移走"
        default:
            hint += "：\(ns.localizedDescription)"
        }
        if let cb = onWriteError {
            cb(hint)
        } else {
            Self.pendingWriteError = hint
        }
    }

    /// 整篇覆盖（归档时从今日笔记里摘掉条目用）
    @discardableResult
    func replaceAll(_ id: String, with content: String) -> Bool {
        guard dirty[id] == nil, let expected = try? aiSnapshot(id) else { return false }
        return writeNow(id, content, expected: expected)
    }

    // MARK: - 新建

    func createEmptyNote(named name: String) throws -> String {
        let id = try validatedRenameID(name)
        guard !hasPendingWrite(id) else { throw FileChangeError.exists(id) }
        let destination = url(for: id)
        // 用一次排他创建同时检查重名和写盘，即使外部同步刚建了文件也不会覆盖。
        let descriptor = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o666))
        guard descriptor >= 0 else {
            let code = errno
            if code == EEXIST { throw FileChangeError.exists(id) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSFilePathErrorKey: destination.path])
        }
        Darwin.close(descriptor)
        selfWrites[destination.path] = Date()
        lastWritten[id] = ""
        notifyChanged()
        return id
    }

    /// 按标题生成唯一笔记 ID（重名自动加序号）
    func uniqueNoteID(base: String) -> String {
        let stem = base.isEmpty ? "未命名笔记" : base
        if !FileManager.default.fileExists(atPath: url(for: stem).path) { return stem }
        var i = 2
        while FileManager.default.fileExists(atPath: url(for: "\(stem) \(i)").path) { i += 1 }
        return "\(stem) \(i)"
    }

    func newNoteID() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return uniqueNoteID(base: "笔记-\(f.string(from: Date()))")
    }

    // MARK: - 窗口位置记忆

    func beginFrameInteraction() { framePersistence.beginInteraction() }
    func endFrameInteraction() { framePersistence.endInteraction() }
    func saveFrame(_ rect: NSRect, for id: String) { framePersistence.save(rect, for: id) }
    func loadFrame(for id: String) -> NSRect? { framePersistence.load(for: id) }
    func flushFrameSaves() { framePersistence.flush() }
}
