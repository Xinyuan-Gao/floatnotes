import AppKit
import SwiftUI

struct MultimodalView: View {
    @ObservedObject var model: MultimodalSessionModel
    @State private var regionMode: RegionMode = .inspect
    @State private var context = ""
    @State private var localAnswerID: UUID?
    @State private var locatedFigure: Int?
    @State private var locatedAnnotation: String?

    enum RegionMode: String, CaseIterable, Identifiable {
        case inspect = "查看", crop = "裁剪", mask = "实色遮盖"

        var label: String {
            switch self {
            case .inspect: return L10n.text("查看")
            case .crop: return L10n.text("裁剪")
            case .mask: return L10n.text("实色遮盖")
            }
        }
        var id: Self { self }
    }

    var body: some View {
        Group {
            if let staged = model.staged {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.text("外发预览")).font(.title2.bold())
                    Text(staged.mode == .vision ? L10n.text("以下是本轮编码后的图片和完整文字范围。")
                         : L10n.text("基于 OCR 文本 · 只发送下列文字。"))
                        .foregroundStyle(.secondary)
                    AIOutboundReviewView(preview: staged.preview, isRetry: model.answer?.status == .incomplete,
                                         confirm: { model.approve(staged.preview.id) }, cancel: model.cancelReview)
                }.padding(20)
            } else {
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    HSplitView {
                        editor.frame(minWidth: 340, idealWidth: 440)
                        conversation.frame(minWidth: 310, idealWidth: 465)
                    }
                    if let incident = model.incident {
                        Divider()
                        Text(incident).font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .accessibilityIdentifier("MultimodalIncident")
                    }
                }
            }
        }
        .accessibilityIdentifier("MultimodalWorkbench")
        .onAppear(perform: model.refreshPins)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.text("多图问答")).font(.title3.bold())
                Text(L10n.text("已选 \(model.batch.photos.count) 张 · 每轮最多 4 张"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.batch.mode == .vision {
                Text(model.configuredLimit > 0 ? L10n.text("当前模型最多 \(model.configuredLimit) 张") : L10n.text("当前模型未配置图像能力"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker(L10n.text("发送方式"), selection: Binding(get: { model.batch.mode }, set: model.setMode)) {
                Text(L10n.text("发送脱敏图像")).tag(MultimodalBatch.Mode.vision)
                Text(L10n.text("仅本地 OCR 文本")).tag(MultimodalBatch.Mode.ocrText)
            }
            .labelsHidden().frame(maxWidth: 165)
            .disabled(model.isStreaming || model.saving)
            Button(L10n.text("切换模型…")) { SettingsWindowController.shared.show() }
                .disabled(model.isStreaming || model.saving)
        }.padding(14)
    }

    private var editor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(L10n.text("本轮素材")).font(.headline)
                    Spacer()
                    Menu(L10n.text("添加已有钉图…")) {
                        let pins = model.eligiblePins
                        ForEach(pins.indices, id: \.self) { index in
                            let id = pins[index]
                            Button(L10n.text("第 \(index + 1) 张钉图")) { model.addPin(id) }
                                .disabled(model.batch.photos.contains(where: { $0.id == id }))
                        }
                        Button(L10n.text("刷新已有钉图"), action: model.refreshPins)
                    }
                    Button(L10n.text("导入图片…"), action: model.importPhoto)
                }
                .disabled(model.isStreaming || model.saving)
                if model.batch.photos.isEmpty {
                    ContentUnavailableView(L10n.text("添加一张钉图或本地图片"), systemImage: "photo.on.rectangle")
                        .frame(minHeight: 160)
                } else {
                    photoStrip
                    if let photo = model.source { photoEditor(photo) }
                }
                Divider()
                contextEditor
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var photoStrip: some View {
        HStack(spacing: 7) {
            ForEach(Array(model.batch.photos.enumerated()), id: \.element.id) { index, photo in
                Button {
                    model.selected = photo.id
                    regionMode = .inspect
                } label: {
                    VStack(spacing: 4) {
                        Image(decorative: photo.source.annotated, scale: 1)
                            .resizable().scaledToFit().frame(width: 60, height: 40)
                        Text(L10n.text("图 \(index + 1)")).font(.caption.weight(model.selected == photo.id ? .bold : .regular))
                    }.frame(maxWidth: .infinity).padding(5)
                }
                .buttonStyle(.bordered)
                .tint(model.selected == photo.id ? .accentColor : .secondary)
                .accessibilityLabel(L10n.text("选择图 \(index + 1)"))
            }
        }
    }

    private func photoEditor(_ photo: MultimodalBatch.Photo) -> some View {
        let index = model.batch.photos.firstIndex(where: { $0.id == photo.id }) ?? 0
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L10n.text("图 \(index + 1)")).font(.headline)
                Spacer()
                Button { model.move(photo.id, by: -1) } label: { Image(systemName: "arrow.left") }
                    .accessibilityLabel(L10n.text("向前移动")).disabled(index == 0)
                Button { model.move(photo.id, by: 1) } label: { Image(systemName: "arrow.right") }
                    .accessibilityLabel(L10n.text("向后移动")).disabled(index + 1 >= model.batch.photos.count)
                Button(L10n.text("移除"), role: .destructive) { model.remove(photo.id) }
            }
            Picker(L10n.text("图片范围"), selection: Binding(get: { photo.variant }, set: { variant in
                model.update(photo.id) { $0.variant = variant }
                if variant == .selection { regionMode = .crop }
            })) {
                Text(L10n.text("当前带标注图")).tag(MultimodalBatch.Variant.annotated)
                Text(L10n.text("仅当前选区")).tag(MultimodalBatch.Variant.selection).disabled(photo.source.selection == nil)
            }.pickerStyle(.segmented)
            Picker(L10n.text("编辑方式"), selection: $regionMode) {
                ForEach(RegionMode.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            MultimodalRegionEditor(photo: photo, mode: regionMode) { rect in
                model.update(photo.id) {
                    if regionMode == .crop { $0.crop = rect }
                    else if $0.masks.count < 32 { $0.masks.append(rect) }
                }
            }.frame(height: 213)
            if regionMode != .inspect {
                Text(regionMode == .crop ? L10n.text("拖出保留范围。更改范围会重新开始对话。") : L10n.text("拖出需遮盖的区域，可叠加多块。预览前会将遮盖烧入像素。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if photo.crop != nil { Button(L10n.text("清除裁剪")) { model.update(photo.id) { $0.crop = nil } } }
                if !photo.masks.isEmpty {
                    Text(L10n.text("已遮盖 \(photo.masks.count) 处")).font(.caption).foregroundStyle(.secondary)
                    Button(L10n.text("撤回最后遮盖")) { model.update(photo.id) { _ = $0.masks.popLast() } }
                }
            }
            if !photo.visibleAnnotations.isEmpty {
                Text(L10n.text("单独附带标注文字")).font(.subheadline.weight(.medium))
                ForEach(photo.visibleAnnotations) { note in
                    Toggle(isOn: Binding(get: { photo.selectedAnnotationIDs.contains(note.id) }, set: { enabled in
                        model.update(photo.id) {
                            if enabled { $0.selectedAnnotationIDs.insert(note.id) }
                            else { $0.selectedAnnotationIDs.remove(note.id) }
                        }
                    })) { Text(verbatim: "\(note.id) · \(note.text)").lineLimit(3) }
                }
            }
            Button(photo.ocr == nil ? L10n.text("对脱敏图执行本地 OCR") : L10n.text("重新执行本地 OCR")) { model.runOCR(photo.id) }
                .disabled(model.recognizing != nil)
            if model.recognizing == photo.id { ProgressView().controlSize(.small).accessibilityLabel(L10n.text("本地识字")) }
            if let ocr = photo.ocr {
                Toggle(L10n.text("附带这张图的已核对 OCR 文本"), isOn: Binding(get: { photo.includesOCR }, set: { enabled in
                    model.update(photo.id) { $0.includesOCR = enabled }
                }))
                Text(verbatim: ocr.text.isEmpty ? L10n.text("无可识别文字") : ocr.text)
                    .font(.caption).textSelection(.enabled)
                if ocr.hasUnreadableRegions {
                    Text(L10n.text("未识别区域 · OCR 输出以外的区域")).font(.caption).foregroundStyle(.secondary)
                    if !ocr.unreadableRegions.isEmpty, let pixels = ocr.decodePreview() {
                        MultimodalFigurePreview(pixels: pixels, highlights: ocr.unreadableRegions)
                            .frame(height: 135).accessibilityLabel(L10n.text("以橙框标记未识别区域的脱敏图片"))
                    }
                    ForEach(Array(ocr.unreadableRegions.prefix(16).enumerated()), id: \.offset) { _, region in
                        Text(uncertainRegion(region)).font(.caption).foregroundStyle(.secondary)
                    }
                    if ocr.unreadableRegions.count > 16 {
                        Text(L10n.text("另有 \(ocr.unreadableRegions.count - 16) 处未确认。")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.disabled(model.isStreaming || model.saving)
    }

    private func uncertainRegion(_ area: CGRect) -> String {
        if area.width >= 0.99 && area.height >= 0.99 { return L10n.text("整张图无可靠识别结果") }
        let x = area.midX < 0.33 ? L10n.text("左侧") : (area.midX > 0.67 ? L10n.text("右侧") : L10n.text("中部"))
        let y = area.midY < 0.33 ? L10n.text("上方") : (area.midY > 0.67 ? L10n.text("下方") : L10n.text("中段"))
        return L10n.text("未识别 · \(x)\(y)")
    }

    private var contextEditor: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.text("可选文字素材")).font(.headline)
            TextField(L10n.text("手动粘贴选中文字"), text: $context)
                .accessibilityIdentifier("MultimodalManualContext")
            Button(L10n.text("加入待选文字")) {
                model.addContext(context)
                context = ""
            }.disabled(context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ForEach(model.batch.context) { item in
                HStack {
                    Toggle(isOn: Binding(get: { item.included }, set: { model.setContext(item.id, include: $0) })) {
                        Text(verbatim: item.text).lineLimit(3)
                    }
                    Button { model.setContext(item.id, include: nil) } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel(L10n.text("移除此段文字"))
                }
            }
        }.disabled(model.isStreaming || model.saving)
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(L10n.text("提问")).font(.headline)
            TextField(L10n.text("输入要问的问题"), text: $model.question, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("MultimodalQuestion")
                .disabled(model.isStreaming || model.saving)
            HStack {
                Toggle(L10n.text("附带当前提问"), isOn: $model.includeQuestion)
                Spacer()
                if !model.batch.turns.isEmpty {
                    Toggle(L10n.text("附带本会话历史"), isOn: $model.includeHistory)
                }
            }.disabled(model.isStreaming || model.saving)
            HStack {
                if model.isStreaming {
                    ProgressView().controlSize(.small)
                    Button(L10n.text("停止生成"), action: model.cancelRequest)
                } else {
                    Button(model.answer?.status == .incomplete ? L10n.text("重新预览后重试…") : L10n.text("查看外发预览…"), action: model.stageOutbound)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.preparing || model.batch.photos.isEmpty || model.saving)
                    if model.preparing { ProgressView().controlSize(.small) }
                }
                Spacer()
            }
            Divider()
            if !model.history.isEmpty {
                Picker(L10n.text("会话内记录"), selection: $localAnswerID) {
                    Text(L10n.text("当前回复")).tag(Optional<UUID>.none)
                    ForEach(model.history) { response in
                        Text(response.snapshot.question.isEmpty ? L10n.text("先前回复") : String(response.snapshot.question.prefix(28)))
                            .tag(Optional(response.id))
                    }
                }.onChange(of: localAnswerID) { _, _ in locatedFigure = nil }
            }
            let displayed = localAnswerID.flatMap { id in model.history.first(where: { $0.id == id }) } ?? model.answer
            ScrollView {
                if let displayed { answerView(displayed, isCurrent: displayed.id == model.answer?.id) }
                else { Text(L10n.text("发送并确认后，回答和图号证据会显示在这里。")).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading) }
            }
        }.padding(15)
        .onChange(of: model.answer?.id) { _, _ in
            localAnswerID = nil
            locatedFigure = nil
        }
    }

    private func sectionLabel(_ title: String) -> String {
        switch title {
        case "单图可见事实": return L10n.text("单图可见事实")
        case "跨图差异": return L10n.text("跨图差异")
        case "推断": return L10n.text("推断")
        case "看不清之处": return L10n.text("看不清之处")
        case "回答正文": return L10n.text("回答正文")
        default: return title
        }
    }

    private func answerView(_ answer: MultimodalSessionModel.Answer, isCurrent: Bool) -> some View {
        let figures = Dictionary(uniqueKeysWithValues: answer.snapshot.images.map {
            ($0.number, answer.snapshot.annotationIDsByImage[$0.imageID] ?? [])
        })
        let refs = MultimodalEvidence.references(in: answer.text, figures: figures)
        return VStack(alignment: .leading, spacing: 10) {
            Text(answer.snapshot.mode == .ocrText ? L10n.text("基于 OCR 文本") : L10n.text("图像问答")).font(.title3.bold())
            if answer.snapshot.mode == .ocrText {
                Text(L10n.text("未识别区域 · 仅以已选 OCR 覆盖范围作答")).font(.caption).foregroundStyle(.secondary)
            }
            if answer.status == .incomplete {
                Label(L10n.text("未完成 · 可单独查看已收到的片段"), systemImage: "exclamationmark.circle").font(.caption)
            }
            ForEach(Array(MultimodalEvidence.sections(in: answer.text).enumerated()), id: \.offset) { _, section in
                Text(sectionLabel(section.title)).font(.headline)
                Text(verbatim: section.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !refs.isEmpty {
                Text(L10n.text("图号证据")).font(.headline)
                ForEach(Array(refs.enumerated()), id: \.offset) { _, reference in
                    if reference.locatable {
                        Button(reference.label) {
                            locatedFigure = reference.number
                            locatedAnnotation = reference.annotationID
                        }
                            .accessibilityLabel(L10n.text("定位\(reference.label)"))
                    } else {
                        Text(verbatim: L10n.text("\(reference.label) · 无法定位")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let locatedFigure, let evidence = answer.snapshot.images.first(where: { $0.number == locatedFigure }),
               let image = evidence.decoded() {
                Text(L10n.text("图 \(locatedFigure) · 本轮快照")).font(.headline)
                let highlight = locatedAnnotation.flatMap { answer.snapshot.annotationBoundsByImage[evidence.imageID]?[$0] }
                MultimodalFigurePreview(pixels: image, highlights: highlight.map { [$0] } ?? [])
                    .frame(height: 245).accessibilityLabel(L10n.text("图 \(locatedFigure) 的脱敏快照"))
            }
            if answer.status != .streaming, !answer.text.isEmpty {
                HStack {
                    Button(L10n.text("复制文本")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer.text, forType: .string)
                    }
                    if isCurrent {
                        Menu(answer.status == .incomplete ? L10n.text("保存未完成片段…") : L10n.text("保存结果…")) {
                            Button(L10n.text("保存到草稿…")) { model.save(.draft) }
                            Button(L10n.text("写入当前笔记…")) { model.save(.note) }
                            Button(L10n.text("替换当前笔记选区…")) { model.save(.replaceSelection) }
                        }.disabled(model.saving)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MultimodalFigurePreview: View {
    let pixels: CGImage
    let highlights: [CGRect]

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / CGFloat(pixels.width), proxy.size.height / CGFloat(pixels.height))
            let width = CGFloat(pixels.width) * scale
            let height = CGFloat(pixels.height) * scale
            ZStack(alignment: .topLeading) {
                Image(decorative: pixels, scale: 1).resizable().frame(width: width, height: height)
                ForEach(Array(highlights.enumerated()), id: \.offset) { _, highlight in
                    Rectangle().strokeBorder(.orange, lineWidth: 3)
                        .frame(width: highlight.width * width, height: highlight.height * height)
                        .offset(x: highlight.minX * width, y: highlight.minY * height)
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MultimodalRegionEditor: View {
    let photo: MultimodalBatch.Photo
    let mode: MultimodalView.RegionMode
    let commit: (CGRect) -> Void
    @GestureState private var gesture: CGRect?

    var body: some View {
        let pixels = photo.variant == .selection ? (photo.source.selection ?? photo.source.annotated) : photo.source.annotated
        GeometryReader { content in
            let ratio = min(content.size.width / CGFloat(pixels.width), content.size.height / CGFloat(pixels.height))
            let picture = CGSize(width: CGFloat(pixels.width) * ratio, height: CGFloat(pixels.height) * ratio)
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(.quaternary)
                ZStack(alignment: .topLeading) {
                    Image(decorative: pixels, scale: 1).resizable().frame(width: picture.width, height: picture.height)
                    ForEach(photo.masks.indices, id: \.self) { index in
                        let mask = photo.masks[index]
                        Rectangle().fill(.black)
                            .frame(width: mask.width * picture.width, height: mask.height * picture.height)
                            .offset(x: mask.minX * picture.width, y: mask.minY * picture.height)
                    }
                    if let crop = photo.crop {
                        Rectangle().strokeBorder(.orange, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                            .frame(width: crop.width * picture.width, height: crop.height * picture.height)
                            .offset(x: crop.minX * picture.width, y: crop.minY * picture.height)
                    }
                    if let gesture {
                        Rectangle().fill(mode == .mask ? .black.opacity(0.80) : .orange.opacity(0.25))
                            .overlay(Rectangle().strokeBorder(mode == .mask ? .white : .orange, lineWidth: 1))
                            .frame(width: gesture.width * picture.width, height: gesture.height * picture.height)
                            .offset(x: gesture.minX * picture.width, y: gesture.minY * picture.height)
                    }
                }
                .frame(width: picture.width, height: picture.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4)
                    .updating($gesture) { value, result, _ in
                        if mode != .inspect { result = normalized(value, in: picture) }
                    }.onEnded { value in
                        guard mode != .inspect, let rect = normalized(value, in: picture) else { return }
                        commit(rect)
                    })
                .accessibilityLabel(L10n.text("框选裁剪或遮盖区域的本地编辑预览"))
            }
        }
    }

    private func normalized(_ value: DragGesture.Value, in size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        func coordinate(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, p.x / size.width)), y: min(1, max(0, p.y / size.height)))
        }
        let start = coordinate(value.startLocation), end = coordinate(value.location)
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(start.x - end.x), height: abs(start.y - end.y))
        return rect.width > 0.005 && rect.height > 0.005 ? rect : nil
    }
}
