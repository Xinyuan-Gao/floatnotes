import AppKit

/// WP06 owns publication and Undo. This package contributes only the reviewed
/// conclusion and the byte-identical redacted attachments from its frozen batch.
@MainActor
enum MultimodalWriteback {
    struct Material {
        let draft: DraftRecord
        let attachments: [ReversibleOperation.Change]
        let markdown: String
    }

    static func material(answer: MultimodalSessionModel.Answer, library: UUID) throws -> Material {
        let incomplete = answer.status == .incomplete
        let title = incomplete ? "多图问答 · 未完成片段" : "多图问答"
        let assets = answer.snapshot.images.map {
            DraftAsset(filename: UUID().uuidString.lowercased() + ".jpg",
                       caption: "脱敏快照", figureNumber: $0.number)
        }
        let changes = zip(assets, answer.snapshot.images).map {
            ReversibleOperation.Change(target: .attachment($0.0.filename), before: nil, after: $0.1.jpeg)
        }
        var body = MultimodalEvidence.safeMarkdown(answer.text)
        if answer.snapshot.mode == .ocrText { body = "基于 OCR 文本\n\n" + body }
        if incomplete { body = "生成未完成，仅保存已收到的片段。\n\n" + body }
        let draft = DraftRecord(libraryID: library, title: title, body: body, assets: assets,
                                source: .init(includeCapturedAt: false), isAIGenerated: true)
        return .init(draft: draft, attachments: changes, markdown: try DraftHandoff.markdown(draft))
    }

    static func save(answer: MultimodalSessionModel.Answer, choice: MultimodalSessionModel.SaveChoice,
                     permitted: @escaping @MainActor () -> Bool, completion: @escaping (Bool) -> Void) {
        guard permitted(), answer.status != .streaming else { completion(false); return }
        let notes = NoteStore.shared
        guard !NoteWindowManager.shared.isChangingNotesDirectory,
              let library = notes.appearanceLibraryID(create: true) else {
            completion(false)
            return
        }
        do {
            let material = try material(answer: answer, library: library)
            switch choice {
            case .draft:
                let reviewed = LibraryOperations.confirmWrite(title: L10n.text("保存到草稿 · \(material.draft.title)"),
                                                               before: nil, after: Data(material.markdown.utf8))
                guard reviewed, permitted(), notes.appearanceLibraryID() == library else { completion(false); return }
                let record = try LibraryOperations.shared.createDraft(material.draft, newAttachments: material.attachments)
                LibraryOperations.shared.showCommitted(record)
                completion(true)
            case .note, .replaceSelection:
                guard let id = NoteWindowManager.shared.activeNoteID,
                      let identity = notes.appearanceIdentity(for: id), identity.libraryID == library else {
                    CaptureToast.shared.show(L10n.text("请先打开要写入的笔记"), accent: .systemOrange)
                    completion(false)
                    return
                }
                if choice == .replaceSelection {
                    NoteWindowManager.shared.replaceSelectionWithMultimodal(material.markdown, title: "替换选区 · " + material.draft.title,
                        displayTitle: L10n.text("替换选区 · \(material.draft.title)"), assets: material.attachments, target: identity, permitted: permitted, completion: completion)
                } else {
                    append(material, target: identity, id: id, permitted: permitted, completion: completion)
                }
            }
        } catch {
            CaptureToast.shared.show(error.localizedDescription, accent: .systemOrange)
            completion(false)
        }
    }

    private static func append(_ material: Material, target: NoteAppearanceIdentity, id: String,
                               permitted: @escaping @MainActor () -> Bool, completion: @escaping (Bool) -> Void) {
        let notes = NoteStore.shared
        let operations = LibraryOperations.shared
        operations.commitWithEditors([id], library: target.libraryID, make: {
            try MainActor.assumeIsolated {
                guard permitted(), notes.resolveAppearanceIdentity(target) == id else {
                    throw CocoaError(.userCancelled)
                }
                let before = try notes.aiSnapshot(id)
                guard let data = before.data else { throw LibraryOperations.Failure.versionChanged(id) }
                let original = try LibraryOperations.markdown(before)
                let separator = original.isEmpty || original.hasSuffix("\n\n") ? "" : (original.hasSuffix("\n") ? "\n" : "\n\n")
                let insertion = separator + material.markdown
                let label = "写入「\(id)」 · " + material.draft.title
                let displayTitle = L10n.text("写入「\(id)」 · \(material.draft.title)")
                guard LibraryOperations.confirmWrite(title: displayTitle, before: nil, after: Data(insertion.utf8)),
                      permitted(), notes.resolveAppearanceIdentity(target) == id else {
                    throw CocoaError(.userCancelled)
                }
                return .init(libraryID: target.libraryID, kind: .insertAI, title: label,
                    changes: material.attachments + [.init(target: .note(id), before: data,
                        after: Data((original + insertion).utf8), expectedVersion: before.version)],
                    attachmentReferences: DraftAttachmentReferences.inMarkdown(original + insertion))
            }
        }, completion: { result in
            operations.presentResult(result)
            completion((try? result.get()) != nil)
        })
    }
}
