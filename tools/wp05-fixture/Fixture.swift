import AppKit

@MainActor
enum WP05Fixture {
    enum Failure: Error { case assertion(String), unsafeScope }
    static var visibleModel: MultimodalSessionModel?
    static var allowLocalReview = true
    private static let noteID = "WP05 Synthetic Note"
    private static let original = Data("# Fixture\r\n\r\nSelect this exact phrase.\r\n\r\nKeep raw spacing.\r\n".utf8)

    static func launch(restart: Bool) {
        Task {
            do {
                let root = try scope()
                if restart { try undo() } else { try await run(root) }
                exit(0)
            } catch {
                fputs("WP05 fixture failed \(error)\n", stderr)
                exit(4)
            }
        }
    }

    private static func scope() throws -> URL {
        let e = ProcessInfo.processInfo.environment
        guard let root = e["WP05_FIXTURE_ROOT"], root.hasPrefix("/tmp/floatnotes-wp05-selftest."),
              let domain = e["FLOATNOTES_WP05_BUNDLE"], domain.hasPrefix("com.xy.floatnotes.wp05."),
              Bundle.main.bundleIdentifier == domain, e["FLOATNOTES_DEFAULT_NOTES_DIRECTORY"] == root + "/notes",
              e["FLOATNOTES_APPEARANCE_DIRECTORY"] == root + "/appearance",
              e["FLOATNOTES_EDGE_TABS_DIRECTORY"] == root + "/edge-tabs",
              e["FLOATNOTES_REVERSIBLE_DIRECTORY"] == root + "/reversible",
              e["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"] == root + "/test-credentials.json",
              NoteStore.shared.root.resolvingSymlinksInPath().path == URL(fileURLWithPath: root + "/notes").resolvingSymlinksInPath().path
        else { throw Failure.unsafeScope }
        return URL(fileURLWithPath: root, isDirectory: true)
    }

    private static func run(_ root: URL) async throws {
        guard let port = ProcessInfo.processInfo.environment["WP05_FIXTURE_PORT"], UInt16(port) != nil,
              let generation = MeetingPrivacyShield.presentationGeneration,
              let library = NoteStore.shared.appearanceLibraryID(create: true) else { throw Failure.unsafeScope }
        let settings = Settings.shared
        settings.aiEnabled = true
        settings.aiBaseURL = "http://127.0.0.1:\(port)/v1"
        settings.aiModelName = "WP05 synthetic text"
        settings.aiVisionModelName = "WP05 synthetic vision"
        settings.aiVisionImageLimit = 4
        try AIKeychain.save("fixture-only")
        try original.write(to: NoteStore.shared.url(for: noteID))
        guard let panel = NoteWindowManager.shared.open(noteID, focus: false, createIfMissing: false),
              panel.editorView != nil else { throw Failure.assertion("synthetic target") }
        let store = try LibraryOperations.shared.ready(expectedLibraryID: library)
        try require(try store.history().isEmpty, "baseline history")

        let first = source(red: true, annotation: "A1")
        let second = source(red: false, annotation: "A2")
        let model = MultimodalSessionModel(source: first, generation: generation)
        model.add(second)
        model.add(source(red: true, annotation: "A3"))
        model.add(source(red: false, annotation: "A4"))
        try await settle()
        try require(try requestCount(root) == 0, "opening and arranging send nothing")
        let firstRaster = try MultimodalBatch.raster(for: model.batch.photos[0])
        model.update(first.id) {
            _ = $0.setOCR(.init(text: "OLD-OCR-SENTINEL"), from: firstRaster)
            $0.includesOCR = true
            $0.selectedAnnotationIDs = ["A1"]
        }
        model.addContext("OLD-SELECTED-SENTINEL")
        if let id = model.batch.context.first?.id { model.setContext(id, include: true) }
        model.question = "OLD-QUESTION"
        model.stageOutbound()
        try await wait("first preview") { model.staged != nil }
        guard let oldPreview = model.staged else { throw Failure.assertion("first preview missing") }
        try await settle()
        try require(try requestCount(root) == 0, "review itself sends nothing")
        model.cancelReview()
        model.approve(oldPreview.id)
        try await settle()
        try require(try requestCount(root) == 0, "cancelled approval sends nothing")
        let firstRun = try await send(model, question: "OLD-QUESTION", position: 1, root: root)
        try require(firstRun.images.count == 4, "four native ordered screenshots")
        try require(firstRun.preview.body.range(of: Data("OLD-OCR-SENTINEL".utf8)) != nil, "explicitly approved OCR")

        model.remove(first.id)
        model.includeHistory = true
        let removal = try await send(model, question: "NEW-AFTER-REMOVE", position: 2, root: root)
        try require(removal.images.map(\.imageID).first == second.id && removal.images.count == 3, "frozen old image removed and numbering rebuilt")
        try require(removal.priorTurns.isEmpty && model.history.contains(where: { $0.text.contains("OLD-ANSWER") }),
                    "old story remains local only")
        try assertAbsent(removal, markers: ["OLD-QUESTION", "OLD-OCR-SENTINEL", "OLD-SELECTED-SENTINEL", "OLD-ANSWER", firstRun.images[0].dataURL])
        model.save(.note)
        try await wait("note writeback") { !model.saving }
        try require(model.answer?.saved == true, "native model wrote note after local confirmation")
        let written = try Data(contentsOf: NoteStore.shared.url(for: noteID))
        try require(written.starts(with: original) && written.range(of: Data("脱敏快照".utf8)) != nil,
                    "append preserves original CRLF prefix and adds relative figures")

        guard let secondPhoto = model.batch.photos.first else { throw Failure.assertion("fixture second") }
        let priorRaster = try MultimodalBatch.raster(for: secondPhoto)
        model.update(second.id) {
            _ = $0.setOCR(.init(text: "MASK-OLD-OCR"), from: priorRaster)
            $0.includesOCR = true
        }
        model.update(second.id) { $0.masks = [CGRect(x: 0, y: 0, width: 0.5, height: 1)] }
        model.includeHistory = true
        let masked = try await send(model, question: "NEW-AFTER-MASK", position: 3, root: root)
        try require(masked.priorTurns.isEmpty && priorRaster.jpeg != masked.images[0].jpeg, "mask refresh discards prior outbound rendition")
        try assertAbsent(masked, markers: ["MASK-OLD-OCR", "REMOVE-ANSWER", "NEW-AFTER-REMOVE", priorRaster.dataURL])
        let evidence = MultimodalEvidence.references(in: model.answer?.text ?? "", figures: Dictionary(
            uniqueKeysWithValues: masked.images.map { ($0.number, masked.annotationIDsByImage[$0.imageID] ?? []) }))
        try require(evidence.contains(where: { $0.number == 1 && $0.locatable }) &&
                    evidence.contains(where: { $0.number == 9 && !$0.locatable }), "frozen valid mapping and invalid figure")
        model.save(.draft)
        try await wait("draft writeback") { !model.saving }
        try require(model.answer?.saved == true, "native model saved draft after local confirmation")
        let drafts = try LibraryOperations.shared.drafts.entries(in: library)
        try require(drafts.count == 1 && drafts[0].assets.map(\.figureNumber) == [1, 2, 3], "draft preserves ordered figure mapping")
        for (asset, image) in zip(drafts[0].assets, masked.images) {
            try require(try Data(contentsOf: NoteStore.shared.attachmentsDir.appendingPathComponent(asset.filename)) == image.jpeg,
                        "stored raster bytes equal approved preview raster")
        }

        let historyBeforeIncomplete = try store.history()
        _ = try await send(model, question: "EARLY-EOF", position: 4, root: root, expectIncomplete: true)
        try require(model.answer?.text.contains("PARTIAL-ANSWER") == true &&
                    model.incident?.contains("重复计费") == true &&
                    model.question == "EARLY-EOF" && model.batch.photos.count == 3,
                    "EOF is visibly incomplete and preserves input")
        try require(try store.history().count == historyBeforeIncomplete.count, "partial completion cannot silently write")
        allowLocalReview = false
        model.save(.draft)
        try await wait("declined partial local review") { !model.saving }
        allowLocalReview = true
        try require(try store.history().count == historyBeforeIncomplete.count, "declined partial write leaves no operation")
        let noWrite = try Data(contentsOf: NoteStore.shared.url(for: noteID))
        try require(noWrite == written, "premature EOF never changes existing bytes")

        model.question = "CANCEL-ME"
        model.stageOutbound()
        try await wait("cancel preview") { model.staged != nil }
        guard let cancel = model.staged else { throw Failure.assertion("cancel preview missing") }
        try cancel.preview.body.write(to: root.appendingPathComponent("approved-5.json"))
        model.approve(cancel.id)
        try await wait("cancel on wire") { (try? requestCount(root)) == 5 }
        model.cancelRequest()
        model.save(.note)
        try await settle(milliseconds: 500)
        try require(model.answer == nil && (try store.history().count) == historyBeforeIncomplete.count,
                    "cancelled request ID discards late reply and cannot write")

        MultimodalPanel.open(source: source(red: true, annotation: "A1"))
        guard let appModel = visibleModel, NSApp.windows.contains(where: { $0.isVisible && $0 is MultimodalPanel }) else {
            throw Failure.assertion("real panel mounts in ordinary mode")
        }
        appModel.question = "PROTECT-ME"
        appModel.stageOutbound()
        try await wait("native review mounted") { appModel.staged != nil }
        guard let pane = appModel.staged else { throw Failure.assertion("native review missing") }
        try pane.preview.body.write(to: root.appendingPathComponent("approved-6.json"))
        appModel.approve(pane.id)
        try await wait("protected request on wire") { (try? requestCount(root)) == 6 }
        TeleprompterCoordinator.shared.emergencyHide()
        try require(!NSApp.windows.contains(where: { $0.isVisible && $0 is MultimodalPanel }) &&
                    appModel.answer == nil && appModel.staged == nil, "protection synchronously withdraws panel and clears network state")
        MultimodalPanel.open(source: source(red: false, annotation: "A1"))
        try require(!NSApp.windows.contains(where: { $0.isVisible && $0 is MultimodalPanel }), "protection forbids fresh first frame")
        appModel.save(.draft)
        try await settle(milliseconds: 500)
        try require(try store.history().count == historyBeforeIncomplete.count && (try requestCount(root)) == 6,
                    "protected or expired callback cannot dispatch or write")
        UserDefaults.standard.synchronize()
        print("PASS native ordered snapshots, redaction lineage, exact wire data, evidence, EOF, privacy, guarded local writeback")
    }

    private static func undo() throws {
        let notes = NoteStore.shared
        guard let library = notes.appearanceLibraryID() else { throw Failure.unsafeScope }
        let store = try LibraryOperations.shared.ready(expectedLibraryID: library)
        let entries = try store.history().filter { $0.status == .committed }
        try require(entries.count == 2 && Set(entries.map { $0.operation.kind }) == [.insertAI, .createDraft],
                    "distinct process sees persisted note and draft operations")
        let assets = Dictionary(uniqueKeysWithValues: entries.flatMap { record in record.operation.changes.compactMap {
            change -> (String, Data)? in
            if case .attachment(let name) = change.target, let bytes = change.after { return (name, bytes) }
            return nil
        }})
        try require(assets.count == 6, "six separately versioned sanitized assets")
        for entry in entries {
            try require(try store.undo(entry.operationID).status == .undone, "child Undo commits")
            try require(try store.undo(entry.operationID).status == .undone, "duplicate child Undo idempotent")
        }
        try require(try Data(contentsOf: notes.url(for: noteID)) == original, "exact original Markdown bytes restored")
        try require(try LibraryOperations.shared.drafts.entries(in: library).isEmpty, "prior absence of draft restored")
        try require(try store.protectedAttachmentNames().isSuperset(of: assets.keys), "undo history protects detached assets")
        for (name, bytes) in assets {
            try require(try Data(contentsOf: notes.attachmentsDir.appendingPathComponent(name)) == bytes,
                        "protected redacted asset remains byte exact")
        }
        print("PASS distinct process undo restores exact CRLF, draft state, and detached redacted assets protected by history")
    }

    private static func send(_ model: MultimodalSessionModel, question: String, position: Int, root: URL,
                             expectIncomplete: Bool = false) async throws -> MultimodalBatch.Snapshot {
        model.question = question
        model.stageOutbound()
        try await wait("preview \(position)") { model.staged != nil }
        guard let prepared = model.staged else { throw Failure.assertion("missing preview") }
        try prepared.preview.body.write(to: root.appendingPathComponent("approved-\(position).json"))
        model.approve(prepared.id)
        try await wait("completion \(position)") { !model.isStreaming }
        try require(model.answer?.status == (expectIncomplete ? .incomplete : .complete), "finished as expected \(position) · \(model.incident ?? "")")
        try require(try Data(contentsOf: root.appendingPathComponent("request-\(position).json")) == prepared.preview.body,
                    "native approved envelope and raw received bytes match \(position)")
        return prepared
    }

    private static func assertAbsent(_ batch: MultimodalBatch.Snapshot, markers: [String]) throws {
        for marker in markers {
            try require(batch.preview.body.range(of: Data(marker.utf8)) == nil, "old material absent after lineage change")
        }
    }

    private static func source(red: Bool, annotation: String) -> MultimodalBatch.Source {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 92, height: 72, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: red ? 0.94 : 0.22, green: red ? 0.31 : 0.80, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 92, height: 72))
        ctx.setFillColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)
        let pattern = annotation.last?.wholeNumberValue ?? 0
        ctx.fill(CGRect(x: 44 + pattern * 6, y: 10 + pattern, width: 18, height: 16))
        let image = ctx.makeImage()!
        return .init(annotated: image, selection: image,
                     annotations: [.init(id: annotation, text: "synthetic annotation",
                                         bounds: CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.1))])
    }

    private static func wait(_ label: String, until predicate: () -> Bool) async throws {
        for _ in 0..<240 {
            if predicate() { return }
            try await settle(milliseconds: 25)
        }
        throw Failure.assertion("timed out · " + label)
    }

    private static func settle(milliseconds: UInt64 = 110) async throws {
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    private static func requestCount(_ root: URL) throws -> Int {
        let url = root.appendingPathComponent("request-count")
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        return Int(try String(contentsOf: url, encoding: .utf8)) ?? 0
    }

    private static func require(_ valid: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try valid() else { throw Failure.assertion(label) }
        print("PASS " + label)
    }
}
