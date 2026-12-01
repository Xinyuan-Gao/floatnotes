import AppKit
import Combine
import SwiftUI

@MainActor
final class MultimodalPanel: MeetingSensitivePanel, NSWindowDelegate {
    private static var current: MultimodalPanel?
    private let model: MultimodalSessionModel

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func open(source: MultimodalBatch.Source? = nil, anchor: NSRect? = nil) {
        guard let generation = MeetingPrivacyShield.presentationGeneration, Settings.shared.aiEnabled else { return }
        if let existing = current {
            if let source { existing.model.startFromPin(source) }
            existing.orderFrontRegardless()
            return
        }
        let panel = MultimodalPanel(source: source, anchor: anchor, generation: generation)
        current = panel
        panel.orderFrontRegardless()
    }

    static func hideForMeetingPrivacy() {
        guard let panel = current else { return }
        panel.animationBehavior = .none
        panel.orderOut(nil)
        panel.model.close()
        panel.contentView = nil
        panel.close()
    }

    static var hasUnsavedOutput: Bool { current?.model.hasUnsavedOutput ?? false }

    private init(source: MultimodalBatch.Source?, anchor: NSRect?, generation: UInt64) {
        model = MultimodalSessionModel(source: source, generation: generation)
        let screen = NSScreen.screens.first {
            $0.frame.contains(anchor.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation)
        } ?? NSScreen.main
        let area = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1024, height: 780)).insetBy(dx: 12, dy: 12)
        let width = min(area.width, 1060)
        let height = min(area.height, 760)
        let frame = CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        super.init(contentRect: frame, styleMask: [.titled, .resizable, .closable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = L10n.text("钉图 · 多图问答")
        identifier = NSUserInterfaceItemIdentifier("MultimodalPanel")
        setAccessibilityLabel(L10n.text("钉图多图问答"))
        minSize = NSSize(width: min(width, 680), height: min(height, 540))
        isFloatingPanel = true
        level = .floating
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        sharingType = Settings.shared.windowSharingType
        collectionBehavior = [.fullScreenAuxiliary, .transient]
        delegate = self
        contentView = NSHostingView(rootView: MultimodalView(model: model))
    }

    override func cancelOperation(_ sender: Any?) {
        if model.staged != nil { model.cancelReview() }
        else if model.isStreaming { model.cancelRequest() }
        else { close() }
    }

    func windowWillClose(_ notification: Notification) {
        model.close()
        if Self.current === self { Self.current = nil }
    }
}

@MainActor
final class MultimodalSessionModel: ObservableObject {
    struct Answer: Identifiable {
        enum Status { case streaming, complete, incomplete }
        let id: UUID
        let snapshot: MultimodalBatch.Snapshot
        var text = ""
        var status: Status = .streaming
        var saved = false
    }

    @Published private(set) var batch: MultimodalBatch.Session
    @Published private(set) var staged: MultimodalBatch.Snapshot?
    @Published private(set) var answer: Answer?
    @Published private(set) var history: [Answer] = []
    @Published private(set) var preparing = false
    @Published private(set) var recognizing: UUID?
    @Published private(set) var eligiblePins: [UUID] = []
    @Published private(set) var saving = false
    @Published var question = "" { didSet { if oldValue != question { cancelReview() } } }
    @Published var includeQuestion = true { didSet { if oldValue != includeQuestion { cancelReview() } } }
    @Published var includeHistory = false { didSet { if oldValue != includeHistory { cancelReview() } } }
    @Published var selected: UUID?
    @Published var incident: String?

    private let generation: UInt64
    private var closed = false
    private var consent = AIOutboundConsent()
    private var outboundPreparation: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var requestID: UUID?
    private var prepareTicket: UUID?
    private var recognizedTicket: UUID?
    private var configurationObserver: NSObjectProtocol?

    var isStreaming: Bool { requestID != nil }
    var hasUnsavedOutput: Bool {
        ([answer].compactMap { $0 } + history).contains { !$0.saved && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    var source: MultimodalBatch.Photo? { batch.photos.first { $0.id == selected } }
    var configuredLimit: Int {
        (try? AIClient.destination(vision: true).imageLimit) ?? 0
    }

    init(source: MultimodalBatch.Source?, generation: UInt64) {
        batch = .init(source: source)
        selected = source?.id
        self.generation = generation
        refreshPins()
        configurationObserver = NotificationCenter.default.addObserver(forName: AIClient.configurationDidChange,
                                                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.configurationChanged()
            }
        }
    }

    private var permitted: Bool {
        !closed && Settings.shared.aiEnabled && MeetingPrivacyShield.presentationGeneration == generation
    }

    func refreshPins() {
        eligiblePins = permitted ? PinnedImageManager.shared.multimodalPinIDs : []
    }

    func addPin(_ id: UUID) {
        guard permitted, let source = PinnedImageManager.shared.multimodalSnapshot(id) else {
            incident = L10n.text("此钉图已关闭，可以选其他图片。")
            refreshPins()
            return
        }
        add(source)
    }

    func importPhoto() {
        guard permitted, !isStreaming else { return }
        guard batch.photos.count < 4 else { incident = L10n.text("每轮最多 4 张图。请移除一张再导入。"); return }
        guard let pixels = PinnedImageManager.chooseLocalImage(), permitted else { return }
        add(.init(annotated: pixels, selection: pixels))
    }

    func startFromPin(_ source: MultimodalBatch.Source) {
        guard permitted, !saving else { return }
        cancelRequest()
        setPhotos([.init(source: source)])
        question = ""
        selected = source.id
    }

    func add(_ source: MultimodalBatch.Source) {
        guard permitted, !isStreaming, !saving else { return }
        guard !batch.photos.contains(where: { $0.id == source.id }) else { selected = source.id; return }
        guard batch.photos.count < 4 else { incident = L10n.text("每轮最多 4 张图。请移除一张再添加。"); return }
        setPhotos(batch.photos + [.init(source: source)])
        selected = source.id
    }

    func remove(_ id: UUID) {
        guard permitted, !isStreaming, !saving else { return }
        setPhotos(batch.photos.filter { $0.id != id })
        if selected == id { selected = batch.photos.first?.id }
    }

    func move(_ id: UUID, by shift: Int) {
        guard permitted, !isStreaming, !saving,
              let from = batch.photos.firstIndex(where: { $0.id == id }),
              batch.photos.indices.contains(from + shift) else { return }
        var photos = batch.photos
        photos.swapAt(from, from + shift)
        setPhotos(photos)
    }

    func update(_ id: UUID, _ change: (inout MultimodalBatch.Photo) -> Void) {
        guard permitted, !isStreaming, !saving, let index = batch.photos.firstIndex(where: { $0.id == id }) else { return }
        var photos = batch.photos
        change(&photos[index])
        setPhotos(photos)
    }

    private func setPhotos(_ photos: [MultimodalBatch.Photo]) {
        cancelReview()
        let old = batch.id
        batch.replacePhotos(photos)
        if old != batch.id {
            archiveAnswer()
            includeHistory = false
        }
        incident = nil
    }

    func setMode(_ mode: MultimodalBatch.Mode) {
        guard permitted, !isStreaming, !saving else { return }
        let old = batch.id
        cancelReview()
        batch.setMode(mode)
        if old != batch.id {
            archiveAnswer()
            includeHistory = false
        }
        incident = nil
    }

    func addContext(_ text: String) {
        guard permitted, !isStreaming, !saving, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        cancelReview()
        batch.replaceContext(batch.context + [.init(text: text, included: false)])
    }

    func setContext(_ id: UUID, include: Bool?) {
        guard permitted, !isStreaming, !saving else { return }
        cancelReview()
        batch.replaceContext(batch.context.compactMap { item in
            guard item.id == id else { return item }
            guard let include else { return nil }
            return .init(id: item.id, imageID: item.imageID, text: item.text, included: include)
        })
    }

    func runOCR(_ id: UUID) {
        guard permitted, !isStreaming, !saving, recognizing == nil,
              let photo = batch.photos.first(where: { $0.id == id }) else { return }
        recognizing = id
        let ticket = UUID()
        recognizedTicket = ticket
        let geometryRevision = batch.revision
        Task { [weak self] in
            let raster = await Task.detached(priority: .userInitiated) {
                try? MultimodalBatch.raster(for: photo)
            }.value
            guard let self, self.permitted, self.recognizedTicket == ticket else { return }
            guard self.batch.revision == geometryRevision, let raster, let pixels = raster.decoded() else {
                self.recognizing = nil
                self.incident = L10n.text("图片或遮盖已变化，请重新识字。")
                return
            }
            ImageOCR.inspectRedacted(pixels) { [weak self] result in
                guard let self, self.permitted, self.recognizedTicket == ticket else { return }
                self.recognizing = nil
                guard self.batch.revision == geometryRevision else { return }
                guard case .success(let inspection) = result else {
                    self.incident = L10n.text("本地识字失败。可裁剪后重试或切换图像模型。")
                    return
                }
                self.update(id) { item in
                    _ = item.setOCR(.init(text: inspection.text,
                        hasUnreadableRegions: inspection.hasUncertainCoverage || !inspection.unreadableRegions.isEmpty,
                        unreadableRegions: inspection.unreadableRegions, reviewedJPEG: raster.jpeg), from: raster)
                    item.includesOCR = false
                }
                self.incident = L10n.text("已在本地识字。请核对并单独勾选要发送的识字文本。")
            }
        }
    }

    func stageOutbound() {
        guard permitted, !preparing, !isStreaming, !saving else { return }
        cancelReview()
        let ticket = UUID()
        let captured = batch
        let input = includeQuestion ? question : ""
        let sendsHistory = includeHistory
        do {
            let destination = try AIClient.destination(vision: captured.mode == .vision)
            prepareTicket = ticket
            preparing = true
            incident = nil
            outboundPreparation = Task { [weak self] in
                let encoding = Task.detached(priority: .userInitiated) {
                    Result { try captured.prepare(question: input, includeHistory: sendsHistory, destination: destination) }
                }
                let prepared = await withTaskCancellationHandler {
                    await encoding.value
                } onCancel: { encoding.cancel() }
                guard let self, self.permitted, self.prepareTicket == ticket else { return }
                self.prepareTicket = nil
                self.preparing = false
                switch prepared {
                case .success(let snapshot):
                    guard self.batch.isCurrent(snapshot), AIClient.isCurrent(snapshot.preview) else {
                        self.incident = L10n.text("外发设置或图片已变化，请重新查看外发预览。")
                        return
                    }
                    self.consent.stage(snapshot.preview)
                    self.staged = snapshot
                case .failure(let error): self.incident = error.localizedDescription
                }
            }
        } catch { incident = error.localizedDescription }
    }

    func cancelReview() {
        outboundPreparation?.cancel()
        outboundPreparation = nil
        prepareTicket = nil
        preparing = false
        consent.discard()
        staged = nil
    }

    func approve(_ id: UUID) {
        guard permitted, !isStreaming, !saving, let snapshot = staged, id == snapshot.preview.id,
              batch.isCurrent(snapshot),
              let approved = consent.approve(id: id, current: try? AIClient.destination(vision: snapshot.mode == .vision)) else {
            cancelReview()
            incident = L10n.text("外发授权已失效，请重新核对后发送。")
            return
        }
        cancelReview()
        archiveAnswer()
        incident = nil
        let requestID = UUID()
        self.requestID = requestID
        answer = .init(id: requestID, snapshot: snapshot)
        request = Task { [weak self] in
            do {
                let final = try await AIClient.stream(approved: approved) { [weak self] chunk in
                    self?.receive(chunk, id: requestID)
                }
                guard let self, self.accepts(requestID) else { return }
                self.requestID = nil
                self.request = nil
                self.answer?.text = final
                self.answer?.status = .complete
                _ = self.batch.appendTurn(answer: final, from: snapshot)
            } catch {
                guard let self, self.accepts(requestID) else { return }
                self.requestID = nil
                self.request = nil
                self.answer?.status = .incomplete
                if let failure = error as? AIClient.ClientError, case .incompleteStream = failure {
                    self.incident = failure.localizedDescription
                } else {
                    self.incident = L10n.text("未完成 · \(error.localizedDescription) 手动重试可能重复计费，请重新核对外发素材。")
                }
            }
        }
    }

    private func accepts(_ id: UUID) -> Bool { permitted && requestID == id }

    private func receive(_ piece: String, id: UUID) {
        guard accepts(id) else { return }
        answer?.text += piece
    }

    func cancelRequest() {
        guard requestID != nil else { return }
        requestID = nil
        request?.cancel()
        request = nil
        // A cancelled request has no writable result, even if it emitted early deltas.
        answer = nil
        incident = L10n.text("已停止。题目和选图保留，重试前请重新核对。")
    }

    private func configurationChanged() {
        cancelReview()
        cancelRequest()
        archiveAnswer()
        includeHistory = false
        if permitted { incident = L10n.text("模型或凭据已变更。请重新预览外发范围。") }
        else {
            close()
            MultimodalPanel.hideForMeetingPrivacy()
        }
    }

    private func archiveAnswer() {
        if let answer, !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, answer.status != .streaming {
            history.insert(answer, at: 0)
            history = Array(history.prefix(8))
        }
        answer = nil
    }

    func close() {
        closed = true
        cancelReview()
        cancelRequest()
        recognizedTicket = nil
        recognizing = nil
        answer = nil
        history.removeAll()
        question = ""
        batch = .init()
        eligiblePins.removeAll()
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
    }

    enum SaveChoice { case draft, note, replaceSelection }

    func save(_ choice: SaveChoice) {
        guard permitted, !isStreaming, !saving,
              let answer, answer.status != .streaming,
              !answer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        MultimodalWriteback.save(answer: answer, choice: choice, permitted: { [weak self] in
            guard let self else { return false }
            return self.permitted && self.answer?.id == answer.id && self.saving
        }, completion: { [weak self] saved in
            guard let self, self.permitted, self.answer?.id == answer.id else { return }
            self.saving = false
            if saved {
                self.answer?.saved = true
                self.incident = L10n.text("已保存。可从悬页修改记录撤销。")
            }
        })
    }
}
