import AppKit

@MainActor
enum WP07Integration {
    enum Failure: Error { case isolation, assertion(String) }
    static var model: MultimodalSessionModel?
    private static let archiveID = "WP07 Archived Topic"
    private static let previousArchive = Data("# 旧主题\r\n\r\n原有正文。\r\n".utf8)

    static func launch(restart: Bool, edgesOnly: Bool, contextOnly: Bool, dropOnly: Bool, dropUndo: Bool) {
        Task {
            do {
                let root = try verifiedRoot()
                if CommandLine.arguments.contains("--wp11-motion") { try await WP11PresentationStage.run() }
                else if CommandLine.arguments.contains("--wp10-todo") { try await WP10TodoStage.run() }
                else if dropUndo { try await WP09DropStage.undo(root: root) }
                else if dropOnly { try await WP09DropStage.run(root: root) }
                else if contextOnly { try await WP08AppContextStage.run(root: root) }
                else if restart { try await undoAndProtect(root) }
                else { try await primary(root, edgesOnly: edgesOnly) }
                exit(0)
            } catch {
                fputs("WP07 integration failure · \(error)\n", stderr)
                exit(4)
            }
        }
    }

    private static func verifiedRoot() throws -> URL {
        let values = ProcessInfo.processInfo.environment
        guard let root = values["WP07_ROOT"], root.hasPrefix("/tmp/floatnotes-wp07-integration."),
              let id = values["FLOATNOTES_WP07_BUNDLE"], id.hasPrefix("com.xy.floatnotes.wp07."),
              id == Bundle.main.bundleIdentifier,
              values["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"] == root + "/notes",
              values["FLOATNOTES_APPEARANCE_DIRECTORY"] == root + "/appearance",
              values["FLOATNOTES_EDGE_TABS_DIRECTORY"] == root + "/edge-tabs",
              values["FLOATNOTES_REVERSIBLE_DIRECTORY"] == root + "/reversible",
              values["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"] == root + "/test-credentials.json",
              NoteStore.shared.root.resolvingSymlinksInPath().path ==
                  URL(fileURLWithPath: root + "/notes").resolvingSymlinksInPath().path else { throw Failure.isolation }
        return URL(fileURLWithPath: root, isDirectory: true)
    }

    private static func primary(_ root: URL, edgesOnly: Bool) async throws {
        let stage = try await WP07EdgeStage.run(root: root)
        if edgesOnly { return }
        let notes = NoteStore.shared
        guard let library = notes.appearanceLibraryID(), let port = ProcessInfo.processInfo.environment["WP07_PORT"],
              UInt16(port) != nil else { throw Failure.isolation }
        let operations = LibraryOperations.shared
        let store = try operations.ready(expectedLibraryID: library)
        try verifyRollback(in: root)
        try require(!operations.wp07AutoTrashEnabled(library), "升级库自动软删除默认关闭")
        try require(try operations.drafts.entries(in: library).isEmpty, "旧今日笔记仍是正式文件，未进入草稿生命周期")
        let original = try Data(contentsOf: notes.url(for: stage.noteID))
        let daily = try Data(contentsOf: notes.url(for: stage.todayID))
        try original.write(to: root.appendingPathComponent("before-note.bin"))
        try daily.write(to: root.appendingPathComponent("before-daily.bin"))
        try Data(stage.noteID.utf8).write(to: root.appendingPathComponent("note-name.txt"))
        try Data(stage.todayID.utf8).write(to: root.appendingPathComponent("daily-name.txt"))
        try previousArchive.write(to: notes.url(for: archiveID))
        _ = NoteWindowManager.shared.open(stage.noteID, focus: false, createIfMissing: false)

        let settings = Settings.shared
        settings.aiEnabled = true
        settings.aiBaseURL = "http://127.0.0.1:\(port)/v1"
        settings.aiModelName = "WP07 text"
        settings.aiVisionModelName = "WP07 images"
        settings.aiVisionImageLimit = 2
        try AIKeychain.save("wp07-isolated-only")

        let one = picture(privatePixel: false)
        let two = picture(privatePixel: true)
        let first = PinnedImageManager.shared.pin(NSImage(cgImage: one, size: CGSize(width: 128, height: 96)), original: one)
        let second = PinnedImageManager.shared.pin(NSImage(cgImage: two, size: CGSize(width: 128, height: 96)), original: two)
        guard let primary = (first.contentView as? PinnedImageView)?.multimodalSnapshot(),
              let secondary = (second.contentView as? PinnedImageView)?.multimodalSnapshot() else {
            throw Failure.assertion("两张实际 AppKit 钉图快照")
        }
        let initialFrames = [first.frame, second.frame]
        MultimodalPanel.open(source: primary)
        guard let model, NSApp.windows.contains(where: { $0.isVisible && $0 is MultimodalPanel }) else {
            throw Failure.assertion("多图原生面板")
        }
        model.add(secondary)
        let mask = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        model.update(primary.id) { $0.masks = [mask] }
        model.update(secondary.id) { $0.masks = [mask] }
        try require([first.frame, second.frame] == initialFrames, "编排不移动独立钉图")
        try require(try requestCount(root) == 0, "打开面板和脱敏不会外发")
        model.question = "WP07 同一链路两张图"
        model.stageOutbound()
        try await wait("外发预览") { model.staged != nil }
        guard let approved = model.staged else { throw Failure.assertion("缺少外发预览") }
        try require(approved.images.count == 2 && approved.images[0].jpeg == approved.images[1].jpeg,
                    "两张有不同敏感像素的钉图在遮盖后 JPEG 字节一致")
        try require(approved.preview.body.range(of: Data("单图可见事实".utf8)) != nil, "最终提示词使用统一标题")
        try require(try requestCount(root) == 0, "外发预览本身零请求")
        try approved.preview.body.write(to: root.appendingPathComponent("approved.json"))
        model.approve(approved.preview.id)
        try await wait("完整回环回复") { !model.isStreaming && model.answer != nil }
        try require(model.answer?.status == .complete && (try requestCount(root)) == 1, "一次显式批准只发送一个完整请求")
        try require(MultimodalEvidence.sections(in: model.answer?.text ?? "").first?.title == "单图可见事实",
                    "同一回环回复仍能解析旧标题")
        try require(try Data(contentsOf: root.appendingPathComponent("request.json")) == approved.preview.body,
                    "独立回环接收到的完整 JSON 与预览逐字节一致")
        model.save(.draft)
        try await wait("草稿持久化") { !model.saving }
        try require(model.answer?.saved == true, "明确本地确认后生成临时草稿")
        model.save(.note)
        try await wait("笔记持久化") { !model.saving }
        let attached = try Data(contentsOf: notes.url(for: stage.noteID))
        try require(attached.starts(with: original) && attached.range(of: Data("attachments/".utf8)) != nil,
                    "同一结果经另一确认追加相对图片，旧正文前缀字节保留")
        let drafts = try operations.drafts.entries(in: library)
        guard drafts.count == 1, let draft = drafts.first, draft.state == .temporary else {
            throw Failure.assertion("恰好一份临时草稿")
        }
        guard let deadline = draft.deadline else { throw Failure.assertion("临时草稿 UTC 到期") }
        operations.wp07Scan(at: deadline.addingTimeInterval(1))
        guard let pending = try operations.drafts.entries(in: library).first, pending.state == .pending else {
            throw Failure.assertion("虚拟时钟执行真实扫描进入待整理")
        }
        let target = try await operations.wp07Archive(pending, to: archiveID)
        try require(target == archiveID, "待整理经真实归档路径落到既有 Markdown")
        let archived = try Data(contentsOf: notes.url(for: archiveID))
        let rendered = String(decoding: archived, as: UTF8.self)
        try require(archived.starts(with: previousArchive) && rendered.contains("### 图 1") && rendered.contains("### 图 2"),
                    "归档保留原有字节并生成标准图号图链")
        let refs = DraftAttachmentReferences.inMarkdown(rendered)
        try require(refs.count == 2 && !rendered.contains("/Users/"), "归档只含两条相对附件，无本机路径")
        for name in refs {
            let bytes = try Data(contentsOf: notes.attachmentsDir.appendingPathComponent(name))
            try require(bytes == approved.images[0].jpeg, "归档附件等于批准的脱敏 JPEG")
        }
        try require(try operations.drafts.entries(in: library).first?.state == .archived, "归档和来源状态同事务提交")
        try require(Set(try store.history().map { $0.operation.kind }) == [.insertAI, .createDraft, .draftState, .archiveAI],
                    "四个实际状态事务含 AI 写回及其可逆记录")
        try require(try Data(contentsOf: notes.url(for: stage.todayID)) == daily, "旧今日笔记升级及联动后仍逐字节一致")
        notes.flush()
        UserDefaults.standard.synchronize()
        print("PASS P0 primary loop completed before independent restart")
    }

    private static func undoAndProtect(_ root: URL) async throws {
        let notes = NoteStore.shared
        let note = try String(contentsOf: root.appendingPathComponent("note-name.txt"), encoding: .utf8)
        let today = try String(contentsOf: root.appendingPathComponent("daily-name.txt"), encoding: .utf8)
        guard let library = notes.appearanceLibraryID() else { throw Failure.isolation }
        let operations = LibraryOperations.shared
        let store = try operations.ready(expectedLibraryID: library)
        let records = try store.history().filter { $0.status == .committed }
        try require(records.count == 4, "独立进程读到 4 条持久事务")
        for entry in records {
            try require(try store.undo(entry.operationID).status == .undone, "按倒序持久撤销")
            try require(try store.undo(entry.operationID).status == .undone, "重复撤销保持幂等")
        }
        try require(try Data(contentsOf: notes.url(for: note)) ==
                    Data(contentsOf: root.appendingPathComponent("before-note.bin")), "目标 Markdown 恢复原始字节")
        try require(try Data(contentsOf: notes.url(for: today)) ==
                    Data(contentsOf: root.appendingPathComponent("before-daily.bin")), "旧今日笔记保持原始字节")
        try require(try Data(contentsOf: notes.url(for: archiveID)) == previousArchive, "归档目标恢复原始 CRLF 字节")
        try require(try operations.drafts.entries(in: library).isEmpty, "来源草稿恢复到升级前状态")
        let assets = Dictionary(uniqueKeysWithValues: records.flatMap { record in record.operation.changes.compactMap {
            change -> (String, Data)? in
            if case .attachment(let name) = change.target, let bytes = change.after { return (name, bytes) }
            return nil
        }})
        try require(assets.count == 4 && (try store.protectedAttachmentNames()).isSuperset(of: assets.keys),
                    "已脱离正文的附件继续由 Undo 历史保护")
        for (name, bytes) in assets {
            try require(try Data(contentsOf: notes.attachmentsDir.appendingPathComponent(name)) == bytes,
                        "保护的附件原始字节稳定")
        }
        guard let regular = NoteWindowManager.shared.open(note, focus: false, createIfMissing: false),
              let identity = regular.noteAppearanceIdentity,
              let side = NoteWindowManager.shared.open(today, focus: false, createIfMissing: false,
                    edgeFrame: NSRect(x: 155, y: 180, width: 340, height: 370)) else {
            throw Failure.assertion("普通笔记与侧页可恢复")
        }
        MultimodalPanel.open(source: .init(annotated: picture(privatePixel: false)))
        guard let appModel = model else { throw Failure.assertion("重启后原生多图面板") }
        try require(regular.isVisible && side.isVisible && side.isInEdgePage &&
                    NSApp.windows.contains(where: { $0.isVisible && $0 is MultimodalPanel }),
                    "保护前笔记、侧页和多图面板都可见")
        TeleprompterCoordinator.shared.openNote(identity)
        try require(MeetingPrivacyShield.shared.isProtected && !regular.isVisible && !side.isVisible &&
                    regular.title.isEmpty && regular.isAccessibilityHidden() &&
                    !NSApp.windows.contains(where: { $0.isVisible && $0 is MultimodalPanel }) &&
                    appModel.answer == nil && appModel.staged == nil,
                    "进入会议保护同步撤窗、擦除标题和中止多图会话")
        try require(!TeleprompterPrivacyPolicy.isStrictModeEnabled &&
                    TeleprompterPrivacyPolicy.strictAllowlistedCombinationCount == 0, "桌面严格放行组合 0")
        try require(try requestCount(root) == 1, "重启及进入提词均无静默请求")
        print("PASS distinct restart, exact undo, and global meeting protection")
    }

    private static func verifyRollback(in root: URL) throws {
        let fm = FileManager.default
        let scratch = root.appendingPathComponent("rollback")
        let notes = scratch.appendingPathComponent("notes")
        let meta = scratch.appendingPathComponent("appearance")
        let attachments = notes.appendingPathComponent("attachments")
        try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
        let note = notes.appendingPathComponent("旧稿.md")
        let asset = attachments.appendingPathComponent("fixture.png")
        let document = Data("# 旧稿\r\n\r\n![图](attachments/fixture.png)\r\n".utf8), image = Data([7, 8, 9, 4, 2])
        try document.write(to: note)
        try image.write(to: asset)
        let old = NoteAppearanceStore(directory: meta)
        try old.activate(notes, migrating: ["theme.旧稿": "dark"])
        let backupURL = meta.appendingPathComponent("legacy-appearance-backup.plist")
        let backup = try Data(contentsOf: backupURL)
        let flags = try fm.attributesOfItem(atPath: backupURL.path)[.posixPermissions] as? Int
        try require(flags == 0o600, "独立旧库迁移备份权限 0600")
        let state = meta.appendingPathComponent("note-appearance.json")
        try require(fm.fileExists(atPath: state.path), "可定位独立迁移状态")
        let isolatedRecovery = scratch.appendingPathComponent("isolated-recovery-backup.plist")
        try backup.write(to: isolatedRecovery)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: isolatedRecovery.path)
        try Data("SYNTHETIC_INVALID_METADATA".utf8).write(to: state)
        let broken = NoteAppearanceStore(directory: meta)
        var stopped = false
        do { try broken.activate(notes, migrating: ["theme.旧稿": "light"]) } catch { stopped = true }
        try require(stopped && (try Data(contentsOf: backupURL)) == backup,
                    "损坏迁移状态阻断并保留原备份")
        try require(try Data(contentsOf: note) == document && Data(contentsOf: asset) == image,
                    "失败时正文和附件逐字节未改")
        try fm.moveItem(at: state, to: scratch.appendingPathComponent("broken-meta-retained.plist"))
        try Data(contentsOf: isolatedRecovery).write(to: backupURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        let retry = NoteAppearanceStore(directory: meta)
        try retry.activate(notes, migrating: ["theme.旧稿": "light"])
        guard let id = try retry.identity(for: "旧稿", in: notes) else { throw Failure.assertion("迁移后的身份") }
        try require(try retry.overrides(for: id, in: notes)?.theme == "dark", "从独立备份重建，恢复旧主题")
        try require(try Data(contentsOf: note) == document && Data(contentsOf: asset) == image,
                    "恢复后正文和附件仍逐字节一致")
    }

    static func picture(privatePixel: Bool) -> CGImage {
        let ctx = CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 0.4, green: 0.7, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 96))
        ctx.setFillColor(red: privatePixel ? 0.9 : 0.3, green: 0.1, blue: privatePixel ? 0.2 : 0.7, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 57, height: 96))
        return ctx.makeImage()!
    }

    static func wait(_ label: String, predicate: () -> Bool) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw Failure.assertion("超时 · " + label)
    }

    private static func requestCount(_ root: URL) throws -> Int {
        let url = root.appendingPathComponent("request-count")
        if !FileManager.default.fileExists(atPath: url.path) { return 0 }
        return Int(try String(contentsOf: url, encoding: .utf8)) ?? 0
    }

    static func require(_ predicate: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try predicate() else { throw Failure.assertion(label) }
        print("PASS WP07 · " + label)
    }
}
