import SwiftUI
import AppKit

// MARK: - 模型

@MainActor
final class TriageModel: ObservableObject {
    struct Advice {
        var target: String
        var create: Bool
        let reason: String
    }

    enum TargetChoice: Hashable {
        case unavailable, existing(String), create
    }

    private struct Scope: Equatable {
        let root: URL
        let libraryID: UUID?
        let dailyID: String
    }

    private struct Destination: Hashable {
        let name: String
        let create: Bool
    }

    struct LocalReview: Identifiable {
        let id: UUID
        let title: String
        let markdown: String
    }

    private enum LocalWrite {
        case archive([DailyNoteTriage.ArchiveGroup], aiDerived: Bool)
        case trash([DailyEntry])

        var entries: [DailyEntry] {
            switch self {
            case .archive(let groups, _): return groups.flatMap(\.entries)
            case .trash(let entries): return entries
            }
        }

        var targetIDs: [String] {
            if case .archive(let groups, _) = self { return groups.map(\.targetID) }
            return []
        }
    }

    private struct LocalPlan {
        let id: UUID
        let write: LocalWrite
        let scope: Scope
        let libraryID: UUID
        let date: String
        let expected: [String: ReversibleOperation.Snapshot]
        let reviewed: [DailyEntry]
        let counts: [String: Int]
        let oldAdvice: [DailyEntry.ID: Advice]
    }

    private enum LocalReviewError: LocalizedError {
        case changed, collision(String), missing(String)
        var errorDescription: String? {
            switch self {
            case .changed: return L10n.text("摘录、目标或笔记库已改动，请重新预览。")
            case .collision(let id): return L10n.text("《\(id)》已存在，请修改新主题名或选择追加到此主题。")
            case .missing(let id): return L10n.text("找不到可归档的主题《\(id)》，请选择其他目标。")
            }
        }
    }

    private struct AdviceReview {
        let scope: Scope
        let snapshot: [DailyEntry]
        let sourceCounts: [String: Int]
        let topics: Set<String>
        let selectionRevision: Int
    }

    private struct Response: Decodable {
        struct Recommendation: Decodable {
            let id: Int
            let target: String
            let create: Bool
            let reason: String
        }
        let summary: String
        let recommendations: [Recommendation]
    }

    @Published var dailyID = DailyNote.todayID()
    @Published var entries: [DailyEntry] = []
    @Published var selected: Set<DailyEntry.ID> = []
    @Published var topicNotes: [String] = []
    @Published var targetNote = ""
    @Published var newNoteName = ""
    @Published var status = ""
    @Published var statusIsError = false
    @Published private(set) var aiEnabled = Settings.shared.aiEnabled
    @Published private(set) var aiSummary = ""
    @Published private(set) var aiError: String?
    @Published private(set) var advice: [DailyEntry.ID: Advice] = [:]
    @Published private(set) var isGenerating = false
    @Published private(set) var isArchiving = false
    @Published private(set) var consent = AIOutboundConsent()
    @Published private(set) var approvedTopicTitles: Set<String> = []
    @Published private(set) var localReview: LocalReview?
    @Published private(set) var lastUndo: UUID?

    private var localPlan: LocalPlan?
    private var localPreparation: UUID?
    private var adviceReview: AdviceReview?
    private var activeAdviceEntries: [DailyEntry] = []
    private var scope: Scope?
    private var generation: UUID?
    private var requestTask: Task<Void, Never>?
    private var selectionRevision = 0

    var dateLabel: String { dailyID.replacingOccurrences(of: " 今日笔记", with: "") }
    var actionsDisabled: Bool { isArchiving || isGenerating || consent.pending != nil || localReview != nil }
    var hasUnsavedOutput: Bool { !aiSummary.isEmpty || !advice.isEmpty }
    var protectedAttachmentMarkdown: [String] {
        guard scope == currentScope else { return [] }
        return activeAdviceEntries.map(\.raw) + (adviceReview?.snapshot.map(\.raw) ?? [])
            + (localPlan?.write.entries.map(\.raw) ?? [])
    }

    private var currentScope: Scope {
        Scope(root: NoteStore.shared.root, libraryID: NoteStore.shared.appearanceLibraryID(), dailyID: DailyNote.todayID())
    }

    func reload() {
        aiEnabled = Settings.shared.aiEnabled
        if !aiEnabled, generation != nil || !aiSummary.isEmpty || !advice.isEmpty || aiError != nil { clearAdvice() }

        let next = currentScope
        if scope != next {
            if scope != nil { clearAdvice() }
            cancelLocalReview()
            lastUndo = nil
            scope = next
            selected.removeAll()
            approvedTopicTitles = []
            newNoteName = ""
            targetNote = ""
            status = ""
        }
        dailyID = next.dailyID
        let parsed = DailyNoteTriage.parse(NoteStore.shared.load(dailyID))
        entries = parsed.entries
        let validIDs = Set(entries.map(\.id))
        selected.formIntersection(validIDs)
        if advice.keys.contains(where: { !validIDs.contains($0) }) {
            advice = advice.filter { validIDs.contains($0.key) }
        }
        topicNotes = NoteStore.shared.allNoteIDs().filter { $0 != dailyID }
        approvedTopicTitles.formIntersection(topicNotes)
        if !topicNotes.contains(targetNote) { targetNote = topicNotes.first ?? "" }
        if status.isEmpty {
            setStatus(entries.isEmpty ? L10n.text("今天还没有摘录。") : L10n.text("勾选条目，选好目标笔记，然后归档。"))
        }
    }

    func setStatus(_ text: String, error: Bool = false) {
        status = text
        statusIsError = error
    }

    func binding(for entry: DailyEntry) -> Binding<Bool> {
        Binding(get: { self.selected.contains(entry.id) },
                set: { selected in
                    self.selectionChanged()
                    if selected { self.selected.insert(entry.id) }
                    else { self.selected.remove(entry.id) }
                })
    }

    func selectAll() {
        selectionChanged()
        selected = Set(entries.map(\.id))
    }

    func clearSelection() {
        selectionChanged()
        selected.removeAll()
    }

    private var chosen: [DailyEntry] { entries.filter { selected.contains($0.id) } }

    private func target(for item: Advice) -> String? {
        guard let target = try? NoteStore.shared.validatedRenameID(item.target),
              target != dailyID, item.create || topicNotes.contains(target) else { return nil }
        return target
    }

    var canArchiveAdvice: Bool {
        aiEnabled && !actionsDisabled && !chosen.isEmpty && chosen.allSatisfy { entry in
            advice[entry.id].flatMap(target(for:)) != nil
        }
    }

    // MARK: AI 预览与确认

    func setOutboundTopic(_ title: String, included: Bool) {
        guard topicNotes.contains(title) else { return }
        selectionChanged()
        if included { approvedTopicTitles.insert(title) }
        else { approvedTopicTitles.remove(title) }
    }

    private func selectionChanged() {
        selectionRevision += 1
        if consent.pending != nil || (isGenerating && requestTask == nil) {
            finishGeneration()
            setStatus(L10n.text("外发范围已更新，请重新预览。"))
        }
    }

    func configurationChanged() {
        let hadReview = generation != nil || !advice.isEmpty || !aiSummary.isEmpty
        clearAdvice()
        if hadReview { setStatus(L10n.text("AI 接口或凭据已更新，请重新预览。")) }
    }

    func generateAdvice() {
        guard aiEnabled, !actionsDisabled else { return }
        reload()
        guard let scope, !chosen.isEmpty else {
            setStatus(L10n.text("请先勾选要发给 AI 的摘录。"), error: true)
            return
        }
        let token = UUID()
        let selectionAtStart = selectionRevision
        let ids = selected
        let reviewed = counts(in: entries)
        let topics = topicNotes.filter { approvedTopicTitles.contains($0) }
        aiSummary = ""
        aiError = nil
        advice = [:]
        generation = token
        isGenerating = true
        readDaily(in: scope) { [weak self] source in
            guard let self, self.isCurrent(token, scope: scope) else { return }
            guard selectionAtStart == self.selectionRevision, let source else {
                self.finishGeneration(with: L10n.text("无法读取当前编辑器，请重新核对摘录。"))
                return
            }
            let currentCounts = self.counts(in: source)
            let chosen = source.filter { ids.contains($0.id) && reviewed[$0.raw] == currentCounts[$0.raw] }
            guard chosen.count == ids.count else {
                self.finishGeneration(with: L10n.text("部分摘录已修改，请刷新后重新勾选。"))
                return
            }
            do {
                let staged = try AITriageOutbound.prepare(selectedMarkdown: chosen.map(\.raw), approvedTitles: topics)
                self.adviceReview = AdviceReview(scope: scope, snapshot: chosen, sourceCounts: currentCounts,
                                                topics: Set(topics), selectionRevision: selectionAtStart)
                self.consent.stage(staged)
                self.isGenerating = false
            } catch {
                self.finishGeneration(with: error.localizedDescription)
            }
        }
    }

    private func counts(in entries: [DailyEntry]) -> [String: Int] {
        Dictionary(grouping: entries, by: \.raw).mapValues(\.count)
    }

    private func readDaily(in scope: Scope, completion: @escaping ([DailyEntry]?) -> Void) {
        guard scope == currentScope, !NoteWindowManager.shared.isChangingNotesDirectory else {
            completion(nil)
            return
        }
        if let editor = NoteWindowManager.shared.editor(for: scope.dailyID) {
            editor.readForAI { value in
                completion(value.map { DailyNoteTriage.parse(NoteStore.toDiskForm($0)).entries })
            }
        } else {
            completion(DailyNoteTriage.parse(NoteStore.shared.load(scope.dailyID)).entries)
        }
    }

    func confirmAdvice(id: UUID) {
        guard !isGenerating, let token = generation, let review = adviceReview,
              consent.pending?.id == id, isCurrent(token, scope: review.scope) else { return }
        isGenerating = true
        readDaily(in: review.scope) { [weak self] source in
            guard let self, self.isCurrent(token, scope: review.scope),
                  self.consent.pending?.id == id else { return }
            let currentCount = source.map(self.counts(in:)) ?? [:]
            let currentEntries = Set(source?.map(\.id) ?? [])
            guard let source, !source.isEmpty, review.selectionRevision == self.selectionRevision,
                  Set(review.snapshot.map(\.id)) == self.selected, review.topics == self.approvedTopicTitles,
                  review.snapshot.allSatisfy({ currentEntries.contains($0.id) && currentCount[$0.raw] == review.sourceCounts[$0.raw] }) else {
                self.finishGeneration(with: L10n.text("摘录或勾选已变化，请重新预览。"))
                return
            }
            guard let approval = self.consent.approve(id: id, current: try? AIClient.destination(vision: false)) else {
                self.finishGeneration(with: L10n.text("AI 接口已变化，请重新预览。"))
                return
            }
            self.adviceReview = nil
            self.requestAdvice(approval, review: review, token: token)
        }
    }

    private func requestAdvice(_ approval: AIOutboundPreview.Approved, review: AdviceReview, token: UUID) {
        activeAdviceEntries = review.snapshot
        requestTask = Task { [weak self] in
            var buffer = ""
            do {
                guard let self, self.isCurrent(token, scope: review.scope, preview: approval.preview) else { return }
                let text = try await AIClient.stream(approved: approval) { [weak self] delta in
                    guard let self, self.isCurrent(token, scope: review.scope, preview: approval.preview) else { return }
                    buffer += delta
                    if let preview = Self.partialSummary(in: buffer) { self.aiSummary = preview }
                }
                guard self.isCurrent(token, scope: review.scope, preview: approval.preview) else { return }
                let response = try AIClient.decodeJSON(Response.self, from: text)
                self.apply(response, snapshot: review.snapshot, originalCounts: review.sourceCounts, selectionAtStart: review.selectionRevision)
                self.finishGeneration()
            } catch {
                guard let self, self.isCurrent(token, scope: review.scope, preview: approval.preview) else { return }
                self.finishGeneration(with: error.localizedDescription)
            }
        }
    }

    private func isCurrent(_ token: UUID, scope: Scope, preview: AIOutboundPreview? = nil) -> Bool {
        guard generation == token else { return false }
        guard Settings.shared.aiEnabled, scope == currentScope, !NoteWindowManager.shared.isChangingNotesDirectory,
              preview.map(AIClient.isCurrent) ?? true else {
            clearAdvice()
            setStatus(L10n.text("笔记库或 AI 接口已更新，本次整理停止。"))
            return false
        }
        return true
    }

    private func apply(_ response: Response, snapshot: [DailyEntry], originalCounts: [String: Int], selectionAtStart: Int) {
        reload()
        let available = Set(entries.map(\.id))
        let currentCounts = Dictionary(grouping: entries, by: \.raw).mapValues(\.count)
        var all: [DailyEntry.ID: Advice] = [:]
        for item in response.recommendations where (1...snapshot.count).contains(item.id) {
            let id = snapshot[item.id - 1].id
            let name = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard available.contains(id), originalCounts[id.raw] == currentCounts[id.raw],
                  all[id] == nil, !name.isEmpty else { continue }
            all[id] = Advice(target: name, create: item.create, reason: item.reason)
        }
        advice = all
        aiSummary = response.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if selectionRevision == selectionAtStart, selected.isEmpty {
            selected = Set(all.compactMap { id, item in target(for: item) == nil ? nil : id })
        }
        let missing = snapshot.count - all.count
        if missing > 0 { setStatus(L10n.text("有 \(missing) 条未收到建议，可手动归档或重新生成。")) }
        else { setStatus(L10n.text("请核对归档目标，再归档已勾选的条目。")) }
    }

    func cancelAdvice() {
        guard generation != nil else { return }
        requestTask?.cancel()
        finishGeneration()
        setStatus(L10n.text("已取消 AI 整理。"))
    }

    func close() {
        cancelAdvice()
        cancelLocalReview()
    }

    private func clearAdvice() {
        requestTask?.cancel()
        finishGeneration()
        aiSummary = ""
        advice = [:]
    }

    private func finishGeneration(with error: String? = nil) {
        generation = nil
        requestTask = nil
        adviceReview = nil
        activeAdviceEntries = []
        consent.discard()
        isGenerating = false
        aiError = error
    }

    func targetChoice(for entry: DailyEntry) -> Binding<TargetChoice> {
        Binding(get: {
            guard let item = self.advice[entry.id] else { return .unavailable }
            if item.create { return .create }
            return self.topicNotes.contains(item.target) ? .existing(item.target) : .unavailable
        }, set: { choice in
            guard var item = self.advice[entry.id] else { return }
            switch choice {
            case .unavailable: return
            case .existing(let title): item.target = title; item.create = false
            case .create: item.create = true
            }
            self.advice[entry.id] = item
        })
    }

    func newTarget(for entry: DailyEntry) -> Binding<String> {
        Binding(get: { self.advice[entry.id]?.target ?? "" }, set: { name in
            self.advice[entry.id]?.target = name
        })
    }

    /// 只预览流中的 summary 字符串，不把未校验的归档建议暴露给落盘动作。
    static func partialSummary(in json: String) -> String? {
        guard let prefix = json.range(of: #""summary"\s*:\s*""#, options: .regularExpression) else { return nil }
        let bytes = Array(json[prefix.upperBound...].utf8)
        var end = 0
        while end < bytes.count && bytes[end] != 34 {
            if bytes[end] != 92 {
                end += 1
                continue
            }
            guard end + 1 < bytes.count else { break }
            if bytes[end + 1] == 117 {
                guard end + 6 <= bytes.count else { break }
                let code = UInt16(String(decoding: bytes[(end + 2)..<(end + 6)], as: UTF8.self), radix: 16)
                let length = code.map { (0xD800...0xDBFF).contains($0) } == true ? 12 : 6
                guard end + length <= bytes.count else { break }
                end += length
            } else {
                end += 2
            }
        }
        return try? JSONDecoder().decode(String.self, from: Data([34] + bytes.prefix(end) + [34]))
    }

    // MARK: 归档

    func archiveAdvice() {
        guard canArchiveAdvice else {
            setStatus(L10n.text("请给每条已勾选摘录选择有效的归档目标。"), error: true)
            return
        }
        var order: [Destination] = []
        var grouped: [Destination: [DailyEntry]] = [:]
        for entry in chosen {
            guard let item = advice[entry.id], let name = target(for: item) else { continue }
            let destination = Destination(name: name, create: item.create)
            if grouped[destination] == nil { order.append(destination) }
            grouped[destination, default: []].append(entry)
        }
        let groups = order.compactMap { destination -> DailyNoteTriage.ArchiveGroup? in
            guard let entries = grouped[destination] else { return nil }
            return .init(entries: entries, targetID: destination.name, allowsCreation: destination.create,
                         requiresNew: destination.create)
        }
        prepareLocal(.archive(groups, aiDerived: true))
    }

    func archiveSelected() {
        guard !actionsDisabled, !chosen.isEmpty else { return }
        let proposed = newNoteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let creates = !proposed.isEmpty
        let name: String
        if creates, let validated = try? NoteStore.shared.validatedRenameID(proposed) {
            name = validated
        } else if !creates, !targetNote.isEmpty {
            name = targetNote
        } else {
            setStatus(L10n.text("请选择目标笔记，或输入有效的新名字。"), error: true)
            return
        }
        prepareLocal(.archive([.init(entries: chosen, targetID: name, allowsCreation: creates, requiresNew: creates)],
                              aiDerived: false))
    }

    func deleteSelected() {
        guard !actionsDisabled, !chosen.isEmpty else { return }
        prepareLocal(.trash(chosen))
    }

    private func prepareLocal(_ write: LocalWrite) {
        guard let scope, let libraryID = scope.libraryID, scope == currentScope,
              !write.entries.isEmpty else {
            setStatus(L10n.text("未能验证当前笔记库。"), error: true)
            return
        }
        let key = UUID()
        localPreparation = key
        isArchiving = true
        let reviewed = entries
        let reviewedCounts = counts(in: reviewed)
        let date = dateLabel
        let oldAdvice = advice
        let ids = Set(write.targetIDs + [scope.dailyID])
        NoteWindowManager.shared.withSavedNotesForTriage(ids, change: {
            let plan = Result<LocalPlan, Error> {
                guard self.currentScope == scope else { throw LocalReviewError.changed }
                let actual = DailyNoteTriage.parse(NoteStore.shared.load(scope.dailyID)).entries
                let actualIDs = Set(actual.map(\.id))
                let actualCounts = self.counts(in: actual)
                guard write.entries.allSatisfy({ actualIDs.contains($0.id) && reviewedCounts[$0.raw] == actualCounts[$0.raw] })
                else { throw LocalReviewError.changed }
                if case .archive(let groups, _) = write {
                    var targets = Set<String>()
                    for group in groups {
                        guard group.targetID != scope.dailyID, targets.insert(group.targetID).inserted else {
                            throw LocalReviewError.collision(group.targetID)
                        }
                        let exists = FileManager.default.fileExists(atPath: NoteStore.shared.url(for: group.targetID).path)
                        if group.requiresNew, exists { throw LocalReviewError.collision(group.targetID) }
                        if !group.allowsCreation, !exists { throw LocalReviewError.missing(group.targetID) }
                    }
                }
                let expected = try Dictionary(uniqueKeysWithValues: ids.map { ($0, try NoteStore.shared.aiSnapshot($0)) })
                return LocalPlan(id: key, write: write, scope: scope, libraryID: libraryID, date: date,
                                 expected: expected, reviewed: reviewed, counts: reviewedCounts, oldAdvice: oldAdvice)
            }
            return (plan, [])
        }) { [weak self] (result: Result<Result<LocalPlan, Error>, Error>) in
            guard let self, self.localPreparation == key else { return }
            self.localPreparation = nil
            self.isArchiving = false
            guard self.currentScope == scope else { self.reload(); return }
            do {
                let plan = try result.get().get()
                self.localPlan = plan
                self.localReview = self.makeLocalReview(plan)
            } catch {
                self.setStatus(error.localizedDescription, error: true)
                self.reload()
            }
        }
    }

    private func makeLocalReview(_ plan: LocalPlan) -> LocalReview {
        switch plan.write {
        case .archive(let groups, _):
            let diff = groups.map { group in
                let verb = group.requiresNew ? L10n.text("新建") : L10n.text("追加至")
                let previous = plan.expected[group.targetID]?.data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let title = previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "# \(group.targetID)\n\n" : ""
                let snippets = group.entries.map { DailyNoteTriage.reheaded($0, dateString: plan.date) }
                    .joined(separator: "\n\n")
                let removed = group.entries.map(\.raw).joined(separator: "\n\n")
                return "\(verb)《\(group.targetID)》\n\n" + title + snippets + L10n.text("\n\n从今日摘录移出\n\n") + removed
            }.joined(separator: "\n\n————\n\n")
            return LocalReview(id: plan.id, title: L10n.text("确认归档并移出待整理"), markdown: diff)
        case .trash(let entries):
            return LocalReview(id: plan.id, title: L10n.text("确认移入废纸篓"),
                               markdown: entries.map(\.raw).joined(separator: "\n\n"))
        }
    }

    func cancelLocalReview() {
        if localPreparation != nil { isArchiving = false }
        localPreparation = nil
        localReview = nil
        localPlan = nil
    }

    func confirmLocal(id: UUID) {
        guard let plan = localPlan, plan.id == id else { return }
        guard plan.scope == currentScope else {
            cancelLocalReview()
            setStatus(LocalReviewError.changed.localizedDescription, error: true)
            return
        }
        cancelLocalReview()
        isArchiving = true
        let ids = Set(plan.expected.keys)
        NoteWindowManager.shared.withSavedNotesForTriage(ids, change: {
            let result = Result<([DailyNoteTriage.ArchiveResult], UUID?), Error> {
                guard self.currentScope == plan.scope else { throw LocalReviewError.changed }
                switch plan.write {
                case .archive(let groups, let aiDerived):
                    let results = DailyNoteTriage.archive(groups: groups, from: plan.scope.dailyID, dateString: plan.date,
                        reviewedCounts: plan.counts, expectedVersions: plan.expected, expectedLibraryID: plan.libraryID,
                        aiDerived: aiDerived)
                    return (results, results.compactMap(\.operationID).first)
                case .trash(let entries):
                    return ([], try DailyNoteTriage.trash(entries: entries, from: plan.scope.dailyID,
                         expectedLibraryID: plan.libraryID, expectedVersions: plan.expected))
                }
            }
            let changed = (try? result.get().1) != nil ? ids : []
            return (result, changed)
        }) { [weak self] (result: Result<Result<([DailyNoteTriage.ArchiveResult], UUID?), Error>, Error>) in
            guard let self else { return }
            self.isArchiving = false
            self.reload()
            guard self.currentScope == plan.scope else { return }
            do {
                let (results, operation) = try result.get().get()
                if let operation { self.lastUndo = operation }
                switch plan.write {
                case .archive:
                    self.archiveFinished(results, plan: plan)
                case .trash(let entries):
                    self.selected.removeAll()
                    self.advice = [:]
                    self.setStatus(L10n.text("已将 \(entries.count) 条移入废纸篓。"))
                }
            } catch {
                self.setStatus(error.localizedDescription, error: true)
            }
        }
    }

    private func archiveFinished(_ results: [DailyNoteTriage.ArchiveResult], plan: LocalPlan) {
        let moved = results.reduce(0) { $0 + $1.moved }
        let failed = results.reduce(0) { $0 + $1.failed }
        let movedIDs = results.reduce(into: Set<DailyEntry.ID>()) { $0.formUnion($1.movedIDs) }
        if moved > 0 {
            let remaining = plan.reviewed.filter { !movedIDs.contains($0.id) }
            let expectedCounts = counts(in: remaining)
            let actualCounts = counts(in: entries)
            let oldByRaw = Dictionary(grouping: remaining, by: \.raw)
            advice = entries.reduce(into: [:]) { updates, entry in
                guard expectedCounts[entry.raw] == actualCounts[entry.raw],
                      let old = oldByRaw[entry.raw]?[entry.id.occurrence],
                      let item = plan.oldAdvice[old.id] else { return }
                updates[entry.id] = item
            }
        }
        selected.removeAll()
        if failed == 0 && moved > 0 {
            newNoteName = ""
            setStatus(L10n.text("已归档 \(moved) 条到 \(results.count) 篇笔记。"))
        } else {
            let detail = results.compactMap(\.message).first ?? L10n.text("请重新核对后重试。")
            setStatus(L10n.text("已归档 \(moved) 条，\(failed) 条未移动。\(detail)"), error: true)
        }
    }

    func undoLast() {
        guard !actionsDisabled, let id = lastUndo, let scope, let libraryID = scope.libraryID,
              scope == currentScope else { return }
        LibraryOperations.shared.undo(id, expectedLibraryID: libraryID)
    }
}

// MARK: - 视图

struct TriageView: View {

    @ObservedObject var model: TriageModel
    @State private var summaryExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let pending = model.consent.pending {
                AIOutboundReviewView(preview: pending, checking: model.isGenerating,
                                     confirm: { model.confirmAdvice(id: pending.id) },
                                     cancel: model.cancelAdvice)
                    .padding(15)
            } else if let review = model.localReview {
                localReview(review)
            } else {
                if model.aiEnabled { aiArea }
                if model.entries.isEmpty { emptyState } else { entryList }
                Divider()
                bottomBar
            }
        }
        .frame(width: 640, height: 580)
        .onAppear { model.reload() }
        .onDisappear { model.close() }
        .onReceive(NotificationCenter.default.publisher(for: Settings.didChange)) { _ in model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: AIClient.configurationDidChange)) { _ in model.configurationChanged() }
        .onReceive(NotificationCenter.default.publisher(for: NoteStore.didChange)) { _ in
            if !model.isArchiving { model.reload() }
        }
    }

    private func localReview(_ review: TriageModel.LocalReview) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(review.title).font(.headline)
            ScrollView {
                Text(verbatim: review.markdown).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(.quaternary.opacity(0.38), in: .rect(cornerRadius: 8))
            HStack {
                Spacer()
                Button(L10n.text("取消"), action: model.cancelLocalReview)
                Button(L10n.text("确认变更")) { model.confirmLocal(id: review.id) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(15)
        .accessibilityIdentifier("TriageLocalReview")
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.full")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.text("今日笔记 · \(model.dateLabel)"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.text("\(model.entries.count) 条待整理"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.aiEnabled {
                Button {
                    summaryExpanded = true
                    model.generateAdvice()
                } label: {
                    Label(L10n.text("预览 AI 整理"), systemImage: "sparkles")
                }
                .disabled(model.actionsDisabled || model.selected.isEmpty)
                .accessibilityIdentifier("TriageAIOrganize")
                if !model.topicNotes.isEmpty {
                    Menu(model.approvedTopicTitles.isEmpty ? L10n.text("可选主题标题") : L10n.text("发送 \(model.approvedTopicTitles.count) 个主题标题")) {
                        ForEach(model.topicNotes, id: \.self) { title in
                            Toggle(title, isOn: Binding(get: { model.approvedTopicTitles.contains(title) },
                                                        set: { model.setOutboundTopic(title, included: $0) }))
                        }
                    }
                    .fixedSize()
                    .disabled(model.actionsDisabled)
                    .help(L10n.text("逐项勾选允许发送的主题标题"))
                    .accessibilityIdentifier("TriageAITopicTitles")
                }
            }
            Button(L10n.text("全选")) { model.selectAll() }
                .buttonStyle(.link).font(.caption)
                .disabled(model.isArchiving)
            Button(L10n.text("取消选择")) { model.clearSelection() }
                .buttonStyle(.link).font(.caption)
                .disabled(model.isArchiving)
            Button {
                model.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help(L10n.text("重新读取今日笔记"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private var aiArea: some View {
        if model.isGenerating || !model.aiSummary.isEmpty || model.aiError != nil {
            VStack(alignment: .leading, spacing: 8) {
                DisclosureGroup(isExpanded: $summaryExpanded) {
                    if !model.aiSummary.isEmpty {
                        ScrollView {
                            AIMarkdownView(markdown: model.aiSummary, isStreaming: model.isGenerating, fontSize: 12)
                                .padding(.top, 4)
                        }
                        .frame(maxHeight: 124)
                        .accessibilityIdentifier("TriageAISummary")
                    } else if model.isGenerating {
                        Text(L10n.text("正在分析今日摘录…")).foregroundStyle(.secondary)
                    }
                } label: {
                    HStack {
                        Label(L10n.text("今日摘录速览"), systemImage: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        if model.isGenerating {
                            ProgressView().controlSize(.small)
                            Button(L10n.text("取消"), action: model.cancelAdvice).buttonStyle(.link)
                        }
                        if !model.aiSummary.isEmpty {
                            Button(L10n.text("复制速览")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(model.aiSummary, forType: .string)
                            }.buttonStyle(.link)
                        }
                    }
                }
                if let error = model.aiError {
                    HStack {
                        Text(error).foregroundStyle(Color.red).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L10n.text("AI 设置")) { SettingsWindowController.shared.show() }.buttonStyle(.link)
                    }
                }
            }
            .font(.caption)
            .padding(10)
            .background(.tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "checkmark.circle")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text(L10n.text("今天的摘录都整理完了"))
                .foregroundStyle(.secondary)
            Text(L10n.text("读文章时按 ⌥⌘E，摘录会自动攒到这里。"))
                .font(.caption).foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var entryList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.entries) { entry in
                    row(entry)
                    Divider().padding(.leading, 44)
                }
            }
        }
    }

    private func row(_ entry: DailyEntry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            entryContent(entry)
            if model.aiEnabled, let advice = model.advice[entry.id] {
                adviceRow(entry, advice: advice).padding(.leading, 27)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func entryContent(_ entry: DailyEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle(isOn: model.binding(for: entry)) { EmptyView() }
                .labelsHidden()
                .toggleStyle(.checkbox)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    if !entry.time.isEmpty {
                        Text(entry.time)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                }
                if !entry.preview.isEmpty {
                    Text(entry.preview)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if let urlString = entry.url, let url = URL(string: urlString) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.text("打开原文：\(urlString)"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !model.isArchiving { model.binding(for: entry).wrappedValue.toggle() }
        }
        .disabled(model.isArchiving)
    }

    private func adviceRow(_ entry: DailyEntry, advice: TriageModel.Advice) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Label(advice.create ? L10n.text("建议新建《\(advice.target)》") : L10n.text("建议归入《\(advice.target)》"),
                      systemImage: "sparkles")
                    .lineLimit(1)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.tint.opacity(0.09), in: Capsule())
                Spacer(minLength: 5)
                Picker(L10n.text("归档目标"), selection: model.targetChoice(for: entry)) {
                    Text(L10n.text("选择目标…")).tag(TriageModel.TargetChoice.unavailable)
                    ForEach(model.topicNotes, id: \.self) { title in
                        Text(title).tag(TriageModel.TargetChoice.existing(title))
                    }
                    Text(L10n.text("新建笔记…")).tag(TriageModel.TargetChoice.create)
                }
                .labelsHidden()
                .frame(width: 158)
                .accessibilityLabel(L10n.text("调整「\(entry.title)」归档目标"))
                if advice.create {
                    TextField(L10n.text("新笔记名称"), text: model.newTarget(for: entry))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 112)
                }
            }
            if !advice.reason.isEmpty {
                Text(AIMarkdownDocument.inline(advice.reason))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .font(.caption)
        .disabled(model.isArchiving)
    }

    private var bottomBar: some View {
        VStack(spacing: 9) {
            if model.aiEnabled && !model.advice.isEmpty {
                HStack {
                    Spacer()
                    Button(L10n.text("按 AI 建议一键归档已勾选"), action: model.archiveAdvice)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canArchiveAdvice)
                        .accessibilityIdentifier("TriageAIArchive")
                }
            }
            HStack(spacing: 10) {
                Text(L10n.text("归档到"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)

                Picker(L10n.text("归档到"), selection: $model.targetNote) {
                    if model.topicNotes.isEmpty {
                        Text(L10n.text("（还没有别的笔记）")).tag("")
                    }
                    ForEach(model.topicNotes, id: \.self) { id in
                        Text(id).tag(id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 250)

                Text(L10n.text("或新建")).font(.system(size: 12)).foregroundStyle(.secondary)

                TextField(L10n.text("主题笔记名…"), text: $model.newNoteName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 168)

                Spacer()
            }

            HStack(spacing: 10) {
                Text(model.status)
                    .font(.caption)
                    .foregroundStyle(model.statusIsError ? Color.red : Color.secondary)
                    .lineLimit(1)

                Spacer()

                if model.lastUndo != nil {
                    Button(L10n.text("撤销"), action: model.undoLast)
                        .disabled(model.actionsDisabled)
                        .accessibilityIdentifier("TriageUndo")
                }
                Button(L10n.text("移入废纸篓")) { model.deleteSelected() }
                    .disabled(model.actionsDisabled || model.selected.isEmpty)

                Button(L10n.text("归档选中（\(model.selected.count)）")) { model.archiveSelected() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.actionsDisabled || model.selected.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - 窗口

@MainActor
final class TriageWindowController {

    static let shared = TriageWindowController()
    private var window: NSWindow?
    private let model = TriageModel()

    var hasUnsavedOutput: Bool { window?.isVisible == true && model.hasUnsavedOutput }
    var protectedAttachmentMarkdown: [String] { model.protectedAttachmentMarkdown }

    func toggle() {
        if let w = window, w.isVisible { close() } else { show() }
    }

    func show() {
        guard MeetingPrivacyShield.allowsSensitivePresentation else { return }
        let view = TriageView(model: model)
        if let w = window {
            w.contentViewController = NSHostingController(rootView: view)
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let w = MeetingSensitiveWindow(contentViewController: NSHostingController(rootView: view))
        w.title = L10n.text("整理今日笔记")
        w.styleMask = [.titled, .closable, .resizable]
        w.isReleasedWhenClosed = false
        w.level = .normal
        w.center()
        window = w

        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        model.close()
        window?.orderOut(nil)
    }
}
