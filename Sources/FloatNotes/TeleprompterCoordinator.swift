import AppKit
import CoreGraphics

/// The only owner of the verified presentation window and its in-memory grant.
@MainActor
final class TeleprompterCoordinator {
    static let shared = TeleprompterCoordinator()

    private let shield = MeetingPrivacyShield.shared
    private let preparation = TeleprompterPreparation()
    private var policy = TeleprompterPrivacyPolicy()
    private var panel: TeleprompterPanel?
    private var controls: TeleprompterVerificationPanel?
    private var controlsID: UUID?
    private var preparationID: UUID?
    private var preparationOffer: (id: UUID, source: TeleprompterPreparation.Source, ready: Bool)?
    private var cards: [String] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var systemStops: Set<String> = []
    private var timer: Timer?
    private var expiryTimer: Timer?
    private var cancelOrdinaryPresentation: (() -> Void)?
    private var refreshOrdinaryPresentation: (() -> Void)?

    var hasUnsavedPreparation: Bool { preparation.hasUnsavedWork }

    func start(cancelOrdinaryPresentation: @escaping () -> Void,
               refreshOrdinaryPresentation: @escaping () -> Void) {
        guard observers.isEmpty else { return }
        self.cancelOrdinaryPresentation = cancelOrdinaryPresentation
        self.refreshOrdinaryPresentation = refreshOrdinaryPresentation

        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(NSApplication.didChangeScreenParametersNotification, on: center) { $0.screenParametersChanged() }
        observePresentationGeometry(on: center)
        CGDisplayRegisterReconfigurationCallback(Self.displayReconfiguration, nil)
        observe(NSApplication.didHideNotification, on: center) { $0.revoke(.unknownSource) }
        observe(NSWorkspace.activeSpaceDidChangeNotification, on: workspace) { $0.revoke(.spaceChanged) }
        observe(NSWorkspace.willSleepNotification, on: workspace) { $0.stop("sleep", boundary: .sleeping) }
        observe(NSWorkspace.didWakeNotification, on: workspace) { $0.systemStops.remove("sleep") }
        observe(NSWorkspace.sessionDidResignActiveNotification, on: workspace) { $0.stop("session", boundary: .screenLocked) }
        observe(NSWorkspace.sessionDidBecomeActiveNotification, on: workspace) { $0.systemStops.remove("session") }
        observe(Notification.Name("com.apple.screenIsLocked"), on: distributed) { $0.stop("lock", boundary: .screenLocked) }
        observe(Notification.Name("com.apple.screenIsUnlocked"), on: distributed) { $0.systemStops.remove("lock") }

        observers.append((center, center.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    if let menu = notification.object as? NSMenu { MeetingPrivacyShield.shared.track(menu) }
                }
            }))
        observers.append((center, center.addObserver(forName: NSMenu.didEndTrackingNotification,
            object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    if let menu = notification.object as? NSMenu { MeetingPrivacyShield.shared.stopTracking(menu) }
                }
            }))
        if shield.isProtected {
            policy.beginSession()
            suppressOrdinaryPresentation()
        }
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter,
                         _ action: @escaping @MainActor (TeleprompterCoordinator) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }

    private func observePresentationGeometry(on center: NotificationCenter) {
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification, NSWindow.didResizeNotification] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, self.timer != nil,
                          let window = notification.object as? NSWindow, window === self.panel else { return }
                    self.checkBinding()
                }
            }
            observers.append((center, token))
        }
    }

    private static let displayReconfiguration: CGDisplayReconfigurationCallBack = { _, flags, _ in
        guard flags.contains(.beginConfigurationFlag) else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { shared.revoke(.displayConfigurationChanged) }
        } else {
            DispatchQueue.main.async { shared.revoke(.displayConfigurationChanged) }
        }
    }

    /// Both menus offer an initially redacted entry. Real manuscript content
    /// is mounted only after the user explicitly confirms off-share preparation.
    func openFromStatus() {
        if shield.isProtected {
            guard preparationID == nil else { return }
            if preparationOffer != nil { showPreparationOffer() } else { showVerification() }
        } else if let id = NoteWindowManager.shared.activeNoteID,
                  let identity = NoteStore.shared.appearanceIdentity(for: id) {
            openNote(identity)
        } else {
            offerPreparation(.init(text: "", libraryID: NoteStore.shared.appearanceLibraryID(create: true)))
        }
    }

    func openDraft(text: String, libraryID: UUID, isCurrent: (() -> Bool)? = nil) {
        guard NoteStore.shared.appearanceLibraryID() == libraryID else { return }
        offerPreparation(.init(text: text, libraryID: libraryID, isCurrent: isCurrent))
    }

    func openNote(_ identity: NoteAppearanceIdentity) {
        guard !shield.isProtected, systemStops.isEmpty,
              let id = NoteStore.shared.resolveAppearanceIdentity(identity),
              let version = try? NoteStore.shared.aiSnapshot(id),
              let disk = try? LibraryOperations.markdown(version) else { return }
        let pending = NoteStore.shared.pendingMarkdown(for: id)
        let stored = pending ?? disk
        let makeSource: (String) -> TeleprompterPreparation.Source = {
            .init(text: $0, libraryID: identity.libraryID, note: identity, noteVersion: version,
                  acceptedPendingDiskBytes: pending.map { Data(NoteStore.toDiskForm($0).utf8) })
        }
        guard let note = NoteWindowManager.shared.panel(for: id), note.noteAppearanceIdentity == identity,
              let editor = note.editorView, editor.hasLoadedDocumentForPresentation else {
            offerPreparation(makeSource(stored))
            return
        }

        // Submit the selection read to the clicked editor before ordering it out.
        // Neither result is mounted before the separate off-share confirmation.
        let idForOffer = UUID()
        editor.evaluate("window.getSelection()?.toString().trim() ?? ''") { [weak self, weak note] selection in
            guard let self, let note, self.preparationOffer?.id == idForOffer,
                  note.noteAppearanceIdentity == identity,
                  NoteWindowManager.shared.panel(for: id) === note,
                  NoteStore.shared.resolveAppearanceIdentity(identity) == id else { return }
            if let selection = selection as? String, !selection.isEmpty {
                self.completeOffer(id: idForOffer, source: makeSource(selection))
            } else {
                editor.evaluateAsync("return await window.FloatNotes?.flushForClose();") { value in
                    self.completeOffer(id: idForOffer, source: makeSource((value as? String) ?? stored))
                }
            }
        }
        offerPreparation(makeSource(stored), id: idForOffer, ready: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.preparationOffer?.id == idForOffer,
                  self.preparationOffer?.ready == false else { return }
            // Never use a stale selection when WebKit did not finish the snapshot.
            self.revoke(.unknownSource)
            self.showProtectedFallback(noManuscriptMessage: L10n.text("未能读取所选笔记。可以准备空白稿，或结束保护后回到笔记重试。"))
        }
    }

    private func offerPreparation(_ source: TeleprompterPreparation.Source, id: UUID = UUID(), ready: Bool = true) {
        guard !shield.isProtected, systemStops.isEmpty else { return }
        preparationOffer = (id, source, ready)
        policy.beginSession()
        suppressOrdinaryPresentation()
        showPreparationOffer()
    }

    private func completeOffer(id: UUID, source: TeleprompterPreparation.Source) {
        guard preparationOffer?.id == id, preparationOffer?.ready == false else { return }
        preparationOffer = (id, source, true)
        showPreparationOffer()
    }

    private func showPreparationOffer() {
        guard shield.isProtected, systemStops.isEmpty, let offer = preparationOffer else { return }
        let action: (() -> Void)? = offer.ready ? { [weak self] in
            self?.openPreparation(offerID: offer.id)
        } : nil
        let message = offer.ready
            ? L10n.text("准备好提词稿后，可核验单独窗口、标签页或未共享的副屏。也可以在独立设备上查阅。")
            : L10n.text("正在读取所选笔记。读取完成后可以继续准备，也可以结束保护。")
        presentationPanel().showProtection(message: message, onPrepare: action, onEnd: { [weak self] in self?.endSession() })
    }

    private func openBlankPreparation() {
        guard shield.isProtected, policy.isSessionActive, systemStops.isEmpty,
              cards.isEmpty, preparationID == nil, preparationOffer == nil else { return }
        let id = UUID()
        let source = TeleprompterPreparation.Source(text: "", libraryID: NoteStore.shared.appearanceLibraryID(create: true))
        preparationOffer = (id, source, true)
        openPreparation(offerID: id)
    }

    private func openPreparation(offerID: UUID) {
        guard shield.isProtected, systemStops.isEmpty,
              let offer = preparationOffer, offer.id == offerID, offer.ready else { return }
        preparationOffer = nil
        clearVerificationWindows()
        // This is an expressly chosen local authoring step before sharing starts.
        // Ordinary surfaces remain latched and all OS privacy boundaries cancel it.
        policy.endSession()
        preparationID = offerID
        let generation = shield.generation
        preparation.show(offer.source, mayPresent: { [weak self] in
            guard let self else { return false }
            return self.preparationID == offerID && self.shield.isProtected
                && !self.policy.isSessionActive && self.shield.generation == generation && self.systemStops.isEmpty
        }, onReady: { [weak self] cards in
            guard let self, self.preparationID == offerID, self.systemStops.isEmpty, self.shield.isProtected else { return }
            self.preparationID = nil
            self.cards = cards
            self.policy.beginSession()
            self.suppressOrdinaryPresentation()
            self.showVerification()
        }, onDismiss: { [weak self] in
            guard let self, self.preparationID == offerID else { return }
            self.preparationID = nil
            self.policy.beginSession()
            self.showVerification()
        })
    }

    func emergencyHide() {
        if !policy.isSessionActive { policy.beginSession() }
        // First clear the only authorized manuscript surface. Ordinary windows are
        // then denied presentation and synchronously withdrawn without animation.
        revoke(.emergency)
        suppressOrdinaryPresentation()
    }

    func endSession() {
        guard shield.isProtected, systemStops.isEmpty else { return }
        clearVerificationWindows()
        preparation.protect()
        preparationID = nil
        preparationOffer = nil
        cards.removeAll()
        policy.endSession()
        shield.resume()
        EdgeTabs.shared.setEmergencyHidden(false)
        refreshOrdinaryPresentation?()
    }

    /// A visible action for source changes where the conferencing app exposes
    /// no trusted real-time source signal.
    func changeSharingSource() {
        guard policy.isSessionActive else { return }
        revoke(.sharingSourceChanged)
        showVerification()
    }

    func libraryWillChange() {
        revoke(.libraryChanged)
        cards.removeAll()
    }

    private func stop(_ name: String, boundary: TeleprompterPrivacyPolicy.Boundary) {
        systemStops.insert(name)
        revoke(boundary)
    }

    private func revoke(_ boundary: TeleprompterPrivacyPolicy.Boundary) {
        policy.invalidate(boundary)
        clearVerificationWindows()
        preparationOffer = nil
        if preparationID != nil {
            preparation.protect()
            preparationID = nil
            if shield.isProtected, !policy.isSessionActive { policy.beginSession() }
        }
    }

    private func suppressOrdinaryPresentation() {
        shield.protect()
        cancelOrdinaryPresentation?()
        AIPopupPanel.hideForMeetingPrivacy()
        MultimodalPanel.hideForMeetingPrivacy()
        EdgeDropAI.hideForMeetingPrivacy()
        TriageWindowController.shared.close()
        CaptureToast.shared.hideImmediatelyForMeetingPrivacy()
        NoteAppearancePopover.shared.hideForMeetingPrivacy()
        CaptureOverlay.shared.cancel()
        NoteWindowManager.shared.cancelFrameInteraction()
        EdgeTabs.shared.setEmergencyHidden(true)
    }

    private func showVerification() {
        guard shield.isProtected, policy.isSessionActive, systemStops.isEmpty else { return }
        if case .local = policy.state {
            // Never replace a verified view without first going back to protection.
            revoke(.sharingSourceChanged)
        }
        clearVerificationWindows()
        policy.invalidate(.unknownSource)
        let nativeScreens = NSScreen.screens
        let topology = Self.currentTopology()
        guard !cards.isEmpty, !topology.isMirrored, !topology.displays.isEmpty else {
            showProtectedFallback(topology: topology)
            return
        }
        presentationPanel().showProtection(
            message: L10n.text("请在「共享核验」窗口选择共享方式和提词屏幕。也可以在独立设备上查阅。"),
            onEnd: { [weak self] in self?.endSession() })

        // Generic local labels avoid surfacing personalized device names in shared UI.
        let screens = nativeScreens.enumerated().compactMap { offset, screen in
            Self.id(of: screen).map { id in
                TeleprompterVerificationPanel.Display(id: id, name: id == topology.primaryID
                    ? L10n.text("主屏幕") : L10n.text("显示器 \(offset + 1)"))
            }
        }
        let id = UUID()
        let controls = TeleprompterVerificationPanel(displays: screens, selectedDisplayID: topology.primaryID,
            onBegin: { [weak self] route, target, shared in
                guard let self, self.controlsID == id else { return }
                self.beginTest(route: route, target: target, shared: shared)
            }, onConfirm: { [weak self] live, recording in
                guard let self, self.controlsID == id else { return }
                self.confirm(live: live, recording: recording)
            }, onCancel: { [weak self] in
                guard let self, self.controlsID == id else { return }
                self.revoke(.receiverCheckFailed)
                self.showProtectedFallback()
            })
        shield.exempt(controls)
        controlsID = id
        self.controls = controls
        controls.showRoutes()
    }

    private func beginTest(route: TeleprompterVerificationPanel.Route, target: UInt32, shared: UInt32?) {
        guard shield.isProtected, systemStops.isEmpty, let currentControls = controls,
              let screen = NSScreen.screens.first(where: { Self.id(of: $0) == target }),
              let frame = TeleprompterPanel.safeFrame(on: screen) else { testFailed(); return }
        let path: TeleprompterPrivacyPolicy.SharePath
        switch route {
        case .windowOrTab: path = .windowOrTab
        case .otherDisplay:
            guard let shared else { testFailed(); return }
            path = .otherDisplay(sharedDisplayID: shared)
        }
        let display = presentationPanel()
        let proposed = TeleprompterPrivacyPolicy.Placement(displayID: target, frame: frame, level: display.level.rawValue)
        let topology = Self.currentTopology()
        guard let attempt = policy.beginVerification(path: path, placement: proposed, topology: topology, now: Self.now),
              display.showTestCard(frame: frame), let actual = placement(),
              policy.validateVerification(attempt, topology: Self.currentTopology(), placement: actual, now: Self.now),
              currentControls.showReceiverCheck(pathLabel: label(for: path), testCardFrame: actual.frame) else {
            testFailed()
            return
        }
        watchBinding(until: attempt.expiresAt)
    }

    private func confirm(live: Bool, recording: Bool) {
        guard shield.isProtected, systemStops.isEmpty,
              let display = panel, display.isShowingTestCard, let attempt = policy.verification,
              let actual = placement(), !cards.isEmpty,
              policy.confirm(attempt, liveClear: live, recordingClear: recording,
                             topology: Self.currentTopology(), placement: actual, now: Self.now),
              case .local(let grant) = policy.state else {
            testFailed()
            return
        }
        controls?.conceal()
        controls = nil
        controlsID = nil
        guard display.showLocal(frame: actual.frame, pathLabel: label(for: attempt.path), cards: cards,
              mayRender: { [weak self] in self?.localBindingIsValid() == true },
              onHide: { [weak self] in self?.revoke(.unknownSource) }) else { testFailed(); return }
        watchBinding(until: grant.expiresAt)
    }

    private func testFailed() {
        revoke(.receiverCheckFailed)
        showProtectedFallback()
    }

    private func showProtectedFallback(topology: TeleprompterPrivacyPolicy.Topology? = nil,
                                       noManuscriptMessage: String = L10n.text("还没有提词稿。停止共享和录制后，可以准备空白稿。也可以在独立设备上查阅。")) {
        guard shield.isProtected, policy.isSessionActive, systemStops.isEmpty else { return }
        let end: () -> Void = { [weak self] in self?.endSession() }
        if cards.isEmpty {
            presentationPanel().showProtection(message: noManuscriptMessage,
                onPrepare: { [weak self] in self?.openBlankPreparation() }, onEnd: end)
        } else {
            let topology = topology ?? Self.currentTopology()
            if topology.isMirrored || topology.displays.isEmpty {
                presentationPanel().showProtection(
                    message: L10n.text("当前显示配置无法核验共享。可检查镜像和屏幕连接，或在独立设备上查阅。"),
                    onEnd: end)
            } else {
                presentationPanel().showProtection(
                    message: L10n.text("共享核验尚未完成。可重新选择共享方式，或在独立设备上查阅。"),
                    onVerify: { [weak self] in self?.showVerification() }, onEnd: end)
            }
        }
    }

    private func localBindingIsValid() -> Bool {
        guard shield.isProtected, systemStops.isEmpty, let actual = placement() else { return false }
        return policy.validate(topology: Self.currentTopology(), placement: actual, now: Self.now)
    }

    private func watchBinding(until deadline: TimeInterval) {
        expiryTimer?.invalidate()
        let remaining = deadline - Self.now
        guard remaining > 0 else { revoke(.verificationExpired); return }
        let expiry = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.revoke(.verificationExpired) }
        }
        RunLoop.main.add(expiry, forMode: .common)
        expiryTimer = expiry
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBinding() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func checkBinding() {
        if case .local = policy.state {
            if !localBindingIsValid() { revoke(policy.lastBoundary ?? .placementChanged) }
            return
        }
        guard let attempt = policy.verification, panel?.isShowingTestCard == true, let actual = placement(),
              policy.validateVerification(attempt, topology: Self.currentTopology(),
                                          placement: actual, now: Self.now) else {
            revoke(policy.lastBoundary ?? .placementChanged)
            return
        }
    }

    private func screenParametersChanged() {
        let prior: TeleprompterPrivacyPolicy.Topology?
        if case .local(let grant) = policy.state { prior = grant.topology }
        else { prior = policy.verification?.topology }
        let now = Self.currentTopology()
        if now.isMirrored { revoke(.mirrorChanged) }
        else if let prior, prior.primaryID != now.primaryID { revoke(.mainDisplayChanged) }
        else if let prior, !Set(prior.displays.map(\.id)).isSubset(of: Set(now.displays.map(\.id))) {
            revoke(.displayDisconnected)
        } else { revoke(.displayConfigurationChanged) }
    }

    private func clearVerificationWindows() {
        timer?.invalidate()
        timer = nil
        expiryTimer?.invalidate()
        expiryTimer = nil
        panel?.conceal()
        controls?.conceal()
        controls = nil
        controlsID = nil
    }

    private func presentationPanel() -> TeleprompterPanel {
        if let panel { return panel }
        let window = TeleprompterPanel()
        shield.exempt(window)
        panel = window
        return window
    }

    private func placement() -> TeleprompterPrivacyPolicy.Placement? {
        guard let panel, panel.isVisible, let screen = panel.screen, let id = Self.id(of: screen) else { return nil }
        return .init(displayID: id, frame: panel.frame, level: panel.level.rawValue)
    }

    private func label(for path: TeleprompterPrivacyPolicy.SharePath) -> String {
        switch path {
        case .windowOrTab: return L10n.text("单独窗口或标签页")
        case .otherDisplay: return L10n.text("共享其他屏幕")
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func id(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func currentTopology() -> TeleprompterPrivacyPolicy.Topology {
        let nativeScreens = NSScreen.screens
        let screens = nativeScreens.compactMap { screen -> TeleprompterPrivacyPolicy.Display? in
            guard let id = id(of: screen) else { return nil }
            return .init(id: id, frame: screen.frame, visibleFrame: screen.visibleFrame, scale: screen.backingScaleFactor)
        }
        return .init(displays: screens, primaryID: CGMainDisplayID(),
                     isMirrored: screens.count != nativeScreens.count || screens.contains { CGDisplayIsInMirrorSet($0.id) != 0 })
    }
}
