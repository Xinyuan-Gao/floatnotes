import AppKit
import ImageIO
import UniformTypeIdentifiers

extension ImageOCR {
    enum Action {
        case copy
        case appendToNote
    }

    /// Keep the intended note and library stable while Vision or PNG encoding runs.
    private struct Destination {
        let root: URL
        let noteID: String
        let canCreateNote: Bool
        let displayTitle: String
        let isToday: Bool

        init?() {
            let windows = NoteWindowManager.shared
            guard !windows.isChangingNotesDirectory else { return nil }
            let today = DailyNote.todayID()
            let active = windows.activeNoteID
            root = NoteStore.shared.root
            noteID = active ?? today
            canCreateNote = active == nil
            isToday = noteID == today
            displayTitle = isToday ? L10n.text("今日笔记") : noteID
        }

        var isAvailable: Bool {
            guard !NoteWindowManager.shared.isChangingNotesDirectory, NoteStore.shared.root == root else {
                return false
            }
            return canCreateNote || FileManager.default.fileExists(atPath: NoteStore.shared.url(for: noteID).path)
        }
    }

    static func perform(on original: CGImage, action: Action, completion: (() -> Void)? = nil) {
        let target: Destination?
        switch action {
        case .copy:
            target = nil
        case .appendToNote:
            guard let latest = Destination() else {
                report(L10n.text("正在切换笔记目录，请稍后重试"), accent: .systemOrange, completion: completion)
                return
            }
            target = latest
        }

        recognize(original) { result in
            switch result {
            case .success(.noText):
                report(L10n.text("未识别到可提取的文字"), accent: .systemOrange, completion: completion)
            case .success(.text(let text)):
                if let target {
                    append(markdown(for: text), to: target, completion: completion)
                } else {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    guard pasteboard.setString(text, forType: .string) else {
                        report(L10n.text("无法复制识别文字，请重试"), accent: .systemRed, completion: completion)
                        return
                    }
                    report(L10n.text("已复制识别文字（\(text.filter { !$0.isWhitespace }.count) 字）"), completion: completion)
                }
            case .failure(let error):
                AppDelegate.log("[ocr] 识别失败 \(error)")
                report(L10n.text("文字识别失败，请重试"), accent: .systemRed, completion: completion)
            }
        }
    }

    /// Accepts the native-resolution composite, including any visible annotations.
    static func insertImage(_ image: CGImage, completion: (() -> Void)? = nil) {
        guard let target = Destination() else {
            report(L10n.text("正在切换笔记目录，请稍后重试"), accent: .systemOrange, completion: completion)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pngData(for: image)
            DispatchQueue.main.async {
                guard target.isAvailable else {
                    report(L10n.text("笔记或存储位置已变更，请重试"), accent: .systemOrange, completion: completion)
                    return
                }
                guard let data, let name = NoteStore.shared.saveAttachment(
                    data: data, preferredName: nil, mime: "image/png"
                ) else {
                    report(L10n.text("无法保存钉图附件，请检查存储位置"), accent: .systemRed, completion: completion)
                    return
                }
                let imageLink = "![钉图](attachments/\(name))"
                append(imageLink,
                       to: target, attachmentName: name, completion: completion)
            }
        }
    }

    static func saveTemporaryDraft(_ image: CGImage, completion: @escaping (Bool) -> Void) {
        let root = NoteStore.shared.root
        guard let libraryID = NoteStore.shared.appearanceLibraryID(),
              !NoteWindowManager.shared.isChangingNotesDirectory else {
            report(L10n.text("正在切换笔记目录，请稍后重试"), accent: .systemOrange) { completion(false) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pngData(for: image)
            DispatchQueue.main.async {
                guard root == NoteStore.shared.root, libraryID == NoteStore.shared.appearanceLibraryID(),
                      !NoteWindowManager.shared.isChangingNotesDirectory else {
                    CaptureToast.shared.show(L10n.text("笔记库已更改，请重新保存草稿"), accent: .systemOrange)
                    completion(false)
                    return
                }
                guard let data else {
                    CaptureToast.shared.show(L10n.text("无法准备钉图，请重试"), accent: .systemRed)
                    completion(false)
                    return
                }
                completion(LibraryOperations.shared.savePinnedDraft(title: "钉图草稿", image: data))
            }
        }
    }

    private static func append(_ markdown: String, to target: Destination, attachmentName: String? = nil,
                               completion: (() -> Void)?) {
        guard target.isAvailable else {
            discardAttachment(attachmentName, from: target)
            report(L10n.text("笔记或存储位置已变更，请重试"), accent: .systemOrange, completion: completion)
            return
        }
        NoteWindowManager.shared.appendCapture(to: target.noteID, markdown: markdown) { saved in
            if saved {
                let message = target.isToday ? L10n.text("已写入「\(target.displayTitle)」")
                    : L10n.text("已追加到「\(target.displayTitle)」")
                report(message, completion: completion)
            } else {
                discardAttachment(attachmentName, from: target)
                report(L10n.text("无法写入「\(target.displayTitle)」，请检查存储位置后重试"),
                       accent: .systemRed, completion: completion)
            }
        }
    }

    private static func discardAttachment(_ name: String?, from target: Destination) {
        guard let name, NoteStore.shared.root == target.root else { return }
        NoteStore.shared.deleteAttachment(name)
    }

    private static func report(_ message: String, accent: NSColor = .systemGreen, completion: (() -> Void)?) {
        AppDelegate.log("[pin] \(message)")
        CaptureToast.shared.show(message, accent: accent)
        completion?()
    }

    private static func markdown(for text: String) -> String {
        // Each recognized line is a paragraph so reloading the editor preserves
        // line boundaries. Escape Markdown that happens to appear in the image.
        let syntax: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">", "~", "|", "&"]
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { line -> String in
            var escaped = ""
            if let first = line.first, "#+-=".contains(first) { escaped.append("\\") }
            for character in line {
                if syntax.contains(character) { escaped.append("\\") }
                escaped.append(character)
            }
            if let marker = escaped.firstIndex(where: { !$0.isASCII || !$0.isNumber }),
               marker != escaped.startIndex, ".)".contains(escaped[marker]),
               escaped.index(after: marker) < escaped.endIndex,
               escaped[escaped.index(after: marker)].isWhitespace {
                escaped.insert("\\", at: marker)
            }
            return escaped
        }.joined(separator: "\n\n")
    }

    private static func pngData(for image: CGImage) -> Data? {
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(writer, image, nil)
        return CGImageDestinationFinalize(writer) ? buffer as Data : nil
    }
}
