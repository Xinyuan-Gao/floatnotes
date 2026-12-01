import AppKit
import Combine
import SwiftUI

@MainActor
enum EdgeDropAI {
    private static var current: EdgeDropAIPanel?

    static var currentSession: EdgeDropAISession? { current?.session }
    static var hasUnsavedOutput: Bool { currentSession?.hasUnsavedOutput == true }

    static func present(_ payload: EdgeDropPayload, config: EdgeAIActionConfig, library: UUID,
                        permitted: @escaping @MainActor () -> Bool) {
        guard let generation = MeetingPrivacyShield.presentationGeneration,
              NoteStore.shared.appearanceLibraryID() == library, permitted() else { return }
        if hasUnsavedOutput {
            CaptureToast.shared.show(L10n.text("请先保存或关闭上一个投放回答。"), accent: .systemOrange)
            return
        }
        hideForMeetingPrivacy()
        let session = EdgeDropAISession(payload: payload, config: config, library: library,
                                        generation: generation, permitted: permitted)
        let panel = EdgeDropAIPanel(session: session)
        current = panel
        panel.orderFrontRegardless()
        session.stageOutbound()
    }

    static func hideForMeetingPrivacy() { current?.close() }

    fileprivate static func didClose(_ panel: EdgeDropAIPanel) {
        if current === panel { current = nil }
    }
}

@MainActor
final class EdgeDropAISession: ObservableObject {
    enum SaveChoice { case draft, note }

    struct Target: Identifiable {
        let name: String
        let identity: NoteAppearanceIdentity
        var id: NoteAppearanceIdentity { identity }
    }

    @Published private(set) var photos: [MultimodalBatch.Photo]
    @Published private(set) var staged: AIOutboundPreview?
    @Published private(set) var answer = ""
    @Published private(set) var notice: String?
    @Published private(set) var isPreparing = false
    @Published private(set) var isStreaming = false
    @Published private(set) var isEditing = false
    @Published private(set) var isRetry = false
    @Published private(set) var isComplete = false
    @Published private(set) var isSaving = false
    @Published private(set) var operationID: UUID?
    @Published private(set) var noteTargets: [Target] = []

    private var text: [String]
    private var links: [URL]
    private let config: EdgeAIActionConfig
    private let library: UUID
    private let generation: UInt64
    private let remainsPermitted: @MainActor () -> Bool
    private var closed = false
    private var consent = AIOutboundConsent()
    private var preparation: Task<Void, Never>?
    private var preparationID: UUID?
    private var request: Task<Void, Never>?
    private var requestID: UUID?
    private var observers: [NSObjectProtocol] = []
    fileprivate var onDismiss: (() -> Void)?

    var canSave: Bool { permitted && isComplete && !isSaving && operationID == nil && !answer.isEmpty }
    var hasUnsavedOutput: Bool { !answer.isEmpty && operationID == nil }

    init(payload: EdgeDropPayload, config: EdgeAIActionConfig, library: UUID,
         generation: UInt64, permitted: @escaping @MainActor () -> Bool) {
        text = payload.text
        links = payload.links
        photos = payload.images.map { .init(source: .init(annotated: $0.image)) }
        self.config = config
        self.library = library
        self.generation = generation
        remainsPermitted = permitted
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AIClient.configurationDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        })
        observers.append(center.addObserver(forName: NoteWindowManager.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTargets() }
        })
    }

    private var permitted: Bool {
        !closed && MeetingPrivacyShield.presentationGeneration == generation && remainsPermitted()
            && !NoteWindowManager.shared.isChangingNotesDirectory && NoteStore.shared.appearanceLibraryID() == library
    }

    func stageOutbound() {
        guard permitted, !isStreaming, !isSaving, operationID == nil else { return }
        discardPreview()
        notice = nil
        isEditing = false
        do {
            let destination = try AIClient.destination(vision: !photos.isEmpty)
            let input = (text: text, links: links, photos: photos, config: config)
            let ticket = UUID()
            preparationID = ticket
            isPreparing = true
            preparation = Task { [weak self] in
                let encoder = Task.detached(priority: .userInitiated) {
                    Result { try EdgeDropAIRequest.prepare(text: input.text, links: input.links, photos: input.photos,
                                                           config: input.config, destination: destination) }
                }
                let result = await withTaskCancellationHandler { await encoder.value } onCancel: { encoder.cancel() }
                guard let self, self.preparationID == ticket else { return }
                self.preparationID = nil
                self.preparation = nil
                self.isPreparing = false
                guard self.permitted else { self.cancel(); return }
                switch result {
                case .success(let snapshot) where AIClient.isCurrent(snapshot):
                    self.consent.stage(snapshot)
                    self.staged = snapshot
                case .success:
                    self.notice = AIClient.ClientError.expiredReview.localizedDescription
                case .failure(let error):
                    self.notice = error.localizedDescription
                }
            }
        } catch { notice = error.localizedDescription }
    }

    func editImages() {
        guard permitted, !photos.isEmpty, !isStreaming, !isSaving else { return }
        discardPreview()
        isEditing = true
    }

    func updatePhoto(_ id: UUID, _ change: (inout MultimodalBatch.Photo) -> Void) {
        guard permitted, isEditing, let index = photos.firstIndex(where: { $0.id == id }) else { return }
        change(&photos[index])
    }

    func approve(_ id: UUID) {
        guard permitted, !isStreaming, let snapshot = staged, snapshot.id == id else { return }
        guard let approved = consent.approve(id: id, current: try? AIClient.destination(vision: snapshot.destination.vision)) else {
            discardPreview()
            notice = AIClient.ClientError.expiredReview.localizedDescription
            return
        }
        discardPreview()
        answer = ""
        notice = nil
        isComplete = false
        isRetry = true
        isStreaming = true
        let token = UUID()
        requestID = token
        request = Task { [weak self] in
            guard self?.accepts(token) == true else { self?.cancel(); return }
            do {
                let response = try await AIClient.stream(approved: approved, transport: .exactEndpoint) { [weak self] delta in
                    guard let self, self.accepts(token) else { return }
                    self.answer += delta
                }
                guard let self, self.requestID == token else { return }
                guard self.permitted else { self.cancel(); return }
                self.finishRequest()
                self.answer = response
                self.isComplete = true
                self.refreshTargets()
            } catch {
                guard let self, self.requestID == token else { return }
                guard self.permitted else { self.cancel(); return }
                self.finishRequest()
                self.notice = L10n.text("未完成 · \(error.localizedDescription) 手动重试可能重复计费，请重新核对外发素材。")
            }
        }
    }

    private func accepts(_ token: UUID) -> Bool { requestID == token && permitted }

    private func finishRequest() {
        requestID = nil
        request = nil
        isStreaming = false
    }

    func stopRequest() {
        guard requestID != nil else { return }
        request?.cancel()
        finishRequest()
        answer = ""
        notice = L10n.text("已停止。重试前请重新核对外发素材。")
    }

    func cancel() {
        let dismiss = onDismiss
        close()
        dismiss?()
    }

    fileprivate func close() {
        guard !closed else { return }
        closed = true
        discardPreview()
        stopRequest()
        answer = ""
        text.removeAll()
        links.removeAll()
        photos.removeAll()
        noteTargets.removeAll()
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        onDismiss = nil
    }

    private func discardPreview() {
        preparation?.cancel()
        preparation = nil
        preparationID = nil
        isPreparing = false
        staged = nil
        consent.discard()
    }

    private func configurationChanged() {
        guard permitted else { cancel(); return }
        discardPreview()
        stopRequest()
        if !isComplete { notice = L10n.text("模型或凭据已变更。请重新预览外发范围。") }
    }

    private func refreshTargets() {
        guard permitted && isComplete else { return }
        let manager = NoteWindowManager.shared
        let notes = NoteStore.shared
        noteTargets = manager.openIDs.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { name in
            guard let identity = manager.panel(for: name)?.noteAppearanceIdentity,
                  identity.libraryID == library, notes.resolveAppearanceIdentity(identity) == name else { return nil }
            return .init(name: name, identity: identity)
        }
    }

    func copyAnswer() {
        guard permitted, !isStreaming, !answer.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
    }

    func save(_ choice: SaveChoice, target: Target? = nil) {
        guard canSave else { return }
        let body = EdgeDropPayload.sanitizedText(MultimodalEvidence.safeMarkdown(answer))
        guard !body.isEmpty else { return }
        let operations = LibraryOperations.shared
        switch choice {
        case .draft:
            let draft = DraftRecord(libraryID: library, title: L10n.text("AI 动作耳回答"), body: body, isAIGenerated: true)
            finishSave(Result { try operations.createDraft(draft) })
        case .note:
            let current = NoteWindowManager.shared.activeNoteID
            guard let target = target ?? noteTargets.first(where: { $0.name == current }) ?? noteTargets.first else {
                notice = L10n.text("请先打开要写入的笔记")
                return
            }
            let expected: ReversibleOperation.Snapshot
            do {
                let notes = NoteStore.shared
                guard notes.resolveAppearanceIdentity(target.identity) == target.name else {
                    throw LibraryOperations.Failure.versionChanged(target.name)
                }
                expected = try notes.aiSnapshot(target.name)
            } catch {
                finishSave(.failure(error))
                return
            }
            isSaving = true
            operations.commitWithEditors([target.name], library: library, requireCleanEditors: true, make: { [weak self] in
                try MainActor.assumeIsolated {
                    let notes = NoteStore.shared
                    guard let self, self.permitted, self.isSaving else { throw CocoaError(.userCancelled) }
                    guard notes.resolveAppearanceIdentity(target.identity) == target.name,
                          try notes.aiSnapshot(target.name) == expected, let before = expected.data else {
                        throw LibraryOperations.Failure.versionChanged(target.name)
                    }
                    let original = try LibraryOperations.markdown(expected)
                    let separator: String
                    if before.isEmpty || before.suffix(2) == Data([10, 10]) || before.suffix(4) == Data([13, 10, 13, 10]) {
                        separator = ""
                    } else {
                        separator = before.last == 10 ? "\n" : "\n\n"
                    }
                    let addition = separator + body + "\n"
                    let usesCRLF = original.contains("\r\n") && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")
                    let after = before + Data((usesCRLF ? addition.replacingOccurrences(of: "\n", with: "\r\n") : addition).utf8)
                    return .init(libraryID: target.identity.libraryID, kind: .insertAI, title: L10n.text("AI 动作耳 · \(target.name)"),
                        changes: [.init(target: .note(target.name), before: before, after: after,
                                        expectedVersion: expected.version)],
                        attachmentReferences: DraftAttachmentReferences.inMarkdown(String(decoding: after, as: UTF8.self)))
                }
            }, completion: { [weak self] result in self?.finishSave(result) })
        }
    }

    private func finishSave(_ result: Result<ReversibleOperationStore.Record, Error>) {
        isSaving = false
        if case .success(let record) = result { operationID = record.operationID }
        if permitted { LibraryOperations.shared.presentResult(result) }
    }
}

@MainActor
fileprivate final class EdgeDropAIPanel: MeetingSensitivePanel, NSWindowDelegate {
    let session: EdgeDropAISession
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(session: EdgeDropAISession) {
        self.session = session
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let safe = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 760, height: 620)).insetBy(dx: 14, dy: 14)
        let width = min(safe.width, 560), height = min(safe.height, 630)
        let frame = CGRect(x: safe.midX - width / 2, y: safe.midY - height / 2, width: width, height: height)
        super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = L10n.text("AI 动作耳")
        identifier = .init("EdgeDropAIPanel")
        isFloatingPanel = true
        level = .floating
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        sharingType = Settings.shared.windowSharingType
        collectionBehavior = [.fullScreenAuxiliary, .transient]
        delegate = self
        session.onDismiss = { [weak self] in self?.close() }
        contentView = NSHostingView(rootView: EdgeDropAIView(session: session))
    }

    override func cancelOperation(_ sender: Any?) { close() }

    func windowWillClose(_ notification: Notification) {
        session.close()
        contentView = nil
        EdgeDropAI.didClose(self)
    }
}

private struct EdgeDropAIView: View {
    @ObservedObject var session: EdgeDropAISession
    @State private var imageIndex = 0
    @State private var mode: MultimodalView.RegionMode = .mask

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let staged = session.staged {
                if !session.photos.isEmpty {
                    Button(L10n.text("裁剪或遮盖图片…"), action: session.editImages)
                }
                AIOutboundReviewView(preview: staged, isRetry: session.isRetry,
                                     confirm: { session.approve(staged.id) }, cancel: session.cancel)
            } else if session.isEditing {
                pictureEditor
            } else if session.isPreparing {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                output
            }
        }
        .padding(16)
    }

    @ViewBuilder private var pictureEditor: some View {
        if session.photos.indices.contains(imageIndex) {
            let photo = session.photos[imageIndex]
            HStack {
                Picker(L10n.text("预览图片"), selection: $imageIndex) {
                    ForEach(session.photos.indices, id: \.self) { index in
                        Text(L10n.text("图 \(index + 1)")).tag(index)
                    }
                }
                Picker(L10n.text("编辑方式"), selection: $mode) {
                    Text(MultimodalView.RegionMode.mask.label).tag(MultimodalView.RegionMode.mask)
                    Text(MultimodalView.RegionMode.crop.label).tag(MultimodalView.RegionMode.crop)
                }.pickerStyle(.segmented)
            }
            MultimodalRegionEditor(photo: photo, mode: mode) { rect in
                session.updatePhoto(photo.id) {
                    if mode == .crop { $0.crop = rect }
                    else if $0.masks.count < 32 { $0.masks.append(rect) }
                }
            }
            .id(photo.id)
            Text(L10n.text("拖出需遮盖的区域，可叠加多块。预览前会将遮盖烧入像素。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if photo.crop != nil { Button(L10n.text("清除裁剪")) { session.updatePhoto(photo.id) { $0.crop = nil } } }
                if !photo.masks.isEmpty {
                    Button(L10n.text("撤回最后遮盖")) { session.updatePhoto(photo.id) { _ = $0.masks.popLast() } }
                }
                Spacer()
                Button(L10n.text("预览发送内容"), action: session.stageOutbound).buttonStyle(.borderedProminent)
            }
        }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let notice = session.notice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("EdgeDropAIIncident")
            }
            ScrollView {
                AIMarkdownView(markdown: session.answer, isStreaming: session.isStreaming)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
            }
            if session.isStreaming {
                Button(L10n.text("停止生成"), action: session.stopRequest)
            } else {
                HStack {
                    if !session.answer.isEmpty { Button(L10n.text("复制文本"), action: session.copyAnswer) }
                    Spacer()
                    if session.canSave {
                        Button(L10n.text("保存到草稿…")) { session.save(.draft) }
                        Menu(L10n.text("写入笔记…")) {
                            if session.noteTargets.isEmpty { Text(L10n.text("请先打开要写入的笔记")) }
                            ForEach(session.noteTargets) { target in
                                Button(target.name) { session.save(.note, target: target) }
                            }
                        }
                    } else if !session.isComplete {
                        Button(L10n.text("预览发送内容"), action: session.stageOutbound).buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }
}
