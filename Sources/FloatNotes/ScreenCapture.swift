import AppKit
import ScreenCaptureKit

/// One display per capture. The selected Cocoa frame is converted to display-local
/// ScreenCaptureKit points and evaluated with the original display's pixel scale.
enum ScreenCapture {

    // MARK: - 权限

    /// 是否已经有「屏幕录制」权限
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// 申请权限。第一次调用会弹系统提示；已经被拒绝过则只会跳到设置页。
    @discardableResult
    static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// 打开「系统设置 › 隐私与安全性 › 屏幕录制」
    static func openPrivacySettings() {
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 清掉系统里本 App 的屏幕录制授权记录。
    ///
    /// 为什么需要这个：ad-hoc 签名没有稳定身份，TCC 是按 cdhash 认的，
    /// 而每次重新构建 cdhash 都会变。于是系统设置里会挂着一堆同名条目，
    /// 显示「已开启」但对当前这份二进制不生效 —— 用户看到的就是
    /// 「我明明开了，怎么还一直让我去开」。
    /// 清掉之后重新申请，系统会给出干净的一条。
    @discardableResult
    static func resetPermission() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "ScreenCapture", id]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            NSLog("[ScreenCapture] tccutil reset 退出码=\(p.terminationStatus)")
            return p.terminationStatus == 0
        } catch {
            NSLog("[ScreenCapture] tccutil 执行失败: \(error.localizedDescription)")
            return false
        }
    }

    /// 当前这份二进制有没有权限（不发系统提示）
    static var statusText: String {
        hasPermission ? "已授权" : "未授权"
    }

    // MARK: - 截取

    enum Failure: Error, Equatable {
        case permissionDenied
        case displayUnavailable
        case displayChanged
        case emptyFrame
        case blackFrame
        case captureFailed
        case protected

        var heading: String {
            switch self {
            case .permissionDenied: return "屏幕录制未授权"
            case .displayUnavailable, .displayChanged: return "起始屏幕已变化"
            case .emptyFrame: return "截图未返回内容"
            case .blackFrame: return "截图为黑屏"
            case .captureFailed: return "截图服务未能完成捕获"
            case .protected: return "会议保护已开启"
            }
        }

        var detail: String {
            switch self {
            case .permissionDenied: return "可在系统设置授权后重截，也可使用已有钉图或导入图片。"
            case .displayUnavailable, .displayChanged: return "请在当前显示器重新框选，或选择已有图片。"
            case .emptyFrame, .blackFrame: return "请换一块可见区域重截，或选择已有图片。"
            case .captureFailed: return "可重试当前捕获流程，或使用已有钉图及本地图片。"
            case .protected: return "结束提词保护后再截图。"
            }
        }
    }

    static func currentDisplays() -> [CaptureDisplay] {
        var result: [CaptureDisplay] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  !result.contains(where: { $0.id == number.uint32Value || $0.frame == screen.frame }) else {
                continue
            }
            result.append(CaptureDisplay(id: number.uint32Value, frame: screen.frame, scale: screen.backingScaleFactor))
        }
        return result
    }

    @MainActor
    static func capture(selection: CaptureSelection, consentGeneration: UInt64,
                        completion: @escaping (Result<CGImage, Failure>) -> Void) {
        Task { @MainActor in
            let result = await captureSelected(selection, consentGeneration: consentGeneration)
            completion(result)
        }
    }

    @MainActor
    private static func captureSelected(_ selection: CaptureSelection, consentGeneration: UInt64) async
        -> Result<CGImage, Failure> {
        guard MeetingPrivacyShield.presentationGeneration == consentGeneration else { return .failure(.protected) }
        guard hasPermission else { return .failure(.permissionDenied) }
        guard selection.isCurrent(among: currentDisplays()) else { return .failure(.displayChanged) }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard MeetingPrivacyShield.presentationGeneration == consentGeneration else { return .failure(.protected) }
            guard selection.isCurrent(among: currentDisplays()) else { return .failure(.displayChanged) }
            guard let display = content.displays.first(where: { $0.displayID == selection.display.id }) else {
                return .failure(.displayUnavailable)
            }
            guard display.frame.size == selection.display.frame.size else { return .failure(.displayChanged) }

            let privateWindowIDs: Set<CGWindowID> = Settings.shared.hideInScreenShare ? Set(NSApp.windows.compactMap { window in
                guard window.sharingType == .none, window.windowNumber > 0 else { return nil }
                return CGWindowID(window.windowNumber)
            }) : []
            let excluded = content.windows.filter { privateWindowIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            guard abs(CGFloat(filter.pointPixelScale) - selection.display.scale) < 0.01 else {
                return .failure(.displayChanged)
            }

            let config = SCStreamConfiguration()
            config.sourceRect = selection.sourceRect
            config.width = selection.pixelWidth
            config.height = selection.pixelHeight
            config.showsCursor = false
            config.captureResolution = .best
            config.scalesToFit = false

            let image = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CGImage?, Error>) in
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: image) }
                }
            }
            guard MeetingPrivacyShield.presentationGeneration == consentGeneration else { return .failure(.protected) }
            guard selection.isCurrent(among: currentDisplays()) else { return .failure(.displayChanged) }
            guard let image, image.width > 0, image.height > 0 else { return .failure(.emptyFrame) }
            guard image.width == selection.pixelWidth && image.height == selection.pixelHeight else {
                return .failure(.displayChanged)
            }
            let appearance = await Task.detached(priority: .userInitiated) { CaptureFrameInspection.classify(image) }.value
            guard MeetingPrivacyShield.presentationGeneration == consentGeneration else { return .failure(.protected) }
            guard selection.isCurrent(among: currentDisplays()) else { return .failure(.displayChanged) }
            switch appearance {
            case .usable: return .success(image)
            case .empty: return .failure(.emptyFrame)
            case .black: return .failure(.blackFrame)
            }
        } catch {
            guard MeetingPrivacyShield.presentationGeneration == consentGeneration else { return .failure(.protected) }
            return .failure(hasPermission ? .captureFailed : .permissionDenied)
        }
    }

    /// Existing probes supply global Quartz coordinates. They still resolve one
    /// exact display and use the same validation and capture path as the app.
    @MainActor
    static func capture(rect: CGRect, completion: @escaping (CGImage?) -> Void) {
        let cocoa = CGRect(x: rect.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - rect.maxY,
                           width: rect.width, height: rect.height)
        guard let consent = MeetingPrivacyShield.presentationGeneration,
              let display = CaptureDisplay.starting(at: .init(x: cocoa.midX, y: cocoa.midY), among: currentDisplays()),
              let selection = CaptureSelection(display: display, cocoaRect: cocoa) else {
            completion(nil)
            return
        }
        capture(selection: selection, consentGeneration: consent) { completion(try? $0.get()) }
    }

    static func screenPointRect(fromCocoa rect: NSRect) -> CGRect {
        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: mainMaxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// 把截图放进剪贴板。
    ///
    /// 必须**显式声明 `public.png`**，不能图省事直接 `writeObjects([nsImage])` ——
    /// 那样只会写 TIFF，而编辑器（BlockNote）是按 MIME 类型挑块类型的：
    /// 匹配不上 `image/*` 就会退化成「文件附件」而不是内嵌图片。
    /// 顺带给上 TIFF，粘到 Word / 飞书 之类的地方也认。
    static func copyToPasteboard(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()

        let item = NSPasteboardItem()
        var wrote = false

        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
            wrote = true

            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                item.setData(png, forType: .png)
            }
        }
        guard wrote else { return }
        pb.writeObjects([item])
    }
}

/// A recoverable capture failure stays above the source app without activating
/// FloatNotes. Import and authorization are separate explicit actions.
@MainActor
final class CaptureRecoveryPanel: MeetingSensitivePanel {
    private static var current: CaptureRecoveryPanel?

    private enum Action: Int, CaseIterable {
        case retry, reuse, importImage, authorize, dismiss

        var title: String {
            switch self {
            case .retry: return "重截"
            case .reuse: return "复用已有钉图"
            case .importImage: return "导入本地图片…"
            case .authorize: return "授权…"
            case .dismiss: return "关闭"
            }
        }
    }

    private let generation: UInt64
    private let actions: [Action: () -> Void]

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func show(_ failure: ScreenCapture.Failure, canReuse: Bool,
                     retry: @escaping () -> Void, reuse: @escaping () -> Void,
                     importImage: @escaping () -> Void, authorize: @escaping () -> Void) {
        guard let generation = MeetingPrivacyShield.presentationGeneration,
              failure != .protected else { return }
        dismiss()
        let actions: [Action: () -> Void] = [.retry: retry, .reuse: reuse, .importImage: importImage,
                                               .authorize: authorize]
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main else { return }
        let panel = CaptureRecoveryPanel(failure: failure, canReuse: canReuse,
                                         generation: generation, actions: actions)
        let available = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: available.midX - size.width / 2, y: available.minY + 48))
        current = panel
        panel.orderFrontRegardless()
    }

    static func dismiss() {
        current?.orderOut(nil)
        current = nil
    }

    private init(failure: ScreenCapture.Failure, canReuse: Bool, generation: UInt64,
                 actions: [Action: () -> Void]) {
        self.generation = generation
        self.actions = actions
        super.init(contentRect: NSRect(x: 0, y: 0, width: 504, height: 156),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        animationBehavior = .none
        backgroundColor = .windowBackgroundColor
        hasShadow = true
        title = "悬页截图"
        setAccessibilityLabel("截图恢复")
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        sharingType = Settings.shared.windowSharingType

        let heading = NSTextField(labelWithString: failure.heading)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: failure.detail)
        detail.textColor = .secondaryLabelColor
        var options: [Action] = [.retry, .reuse, .importImage]
        if failure == .permissionDenied { options.append(.authorize) }
        options.append(.dismiss)
        let buttons = options.map { action in
            let button = NSButton(title: action.title, target: self, action: #selector(choose(_:)))
            button.tag = action.rawValue
            button.isEnabled = action != .reuse || canReuse
            return button
        }
        let buttonsRow = NSStackView(views: buttons)
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 6
        let group = NSStackView(views: [heading, detail, buttonsRow])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 11
        group.translatesAutoresizingMaskIntoConstraints = false
        let base = NSView(frame: NSRect(origin: .zero, size: contentRect(forFrameRect: frame).size))
        base.addSubview(group)
        contentView = base
        NSLayoutConstraint.activate([
            group.topAnchor.constraint(equalTo: base.topAnchor, constant: 18),
            group.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 18),
            group.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -18),
            group.bottomAnchor.constraint(lessThanOrEqualTo: base.bottomAnchor, constant: -16)
        ])
    }

    override func cancelOperation(_ sender: Any?) { Self.dismiss() }

    @objc private func choose(_ sender: NSButton) {
        guard let choice = Action(rawValue: sender.tag), Self.current === self,
              MeetingPrivacyShield.presentationGeneration == generation else { return }
        let handler = actions[choice]
        Self.dismiss()
        handler?()
    }
}
