import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import Observation
import SwiftUI

/// Non-activating floating NSPanel hosting the on-demand Status & Capture HUD capsule.
///
/// Surfacing rules (Sidelamp v0.5):
/// - Stays hidden when idle in `.standby` or `.wake` unless explicitly summoned via `⇧⌘L`.
/// - Gently surfaces when working outside the foreground main window during `.continuousAmbient`,
///   active live sessions (`L1` blur/minimize/close guard), active reply/Push-to-Talk speech,
///   or triggered reminder alerts.
/// - Immediately hides when locked (`I8`), and preserves user drag-docking and manual dismissal.
@MainActor
@Observable
final class MacCompanionPanelController {
    private(set) var isVisible = false
    var isExpanded = true
    var autoShowInBackground = true {
        didSet { syncAutoPresence() }
    }

    private var pinnedByUser = false
    private var explicitlySummoned = false
    private var dismissedByUserForCurrentActivity = false
    private var isAppActive = true
    private var isMainWindowVisible = true
    private var lastForegroundMain = true

    @ObservationIgnored private var panel: CompanionFloatingPanel?
    @ObservationIgnored private var hostingView: CompanionHostingView?
    @ObservationIgnored private var panelFrameRefreshScheduled = false
    @ObservationIgnored private var observationToken: UInt64 = 0
    @ObservationIgnored private var reminderSurfaceTask: Task<Void, Never>?
    @ObservationIgnored private var reminderSurfaceActive = false
    @ObservationIgnored private weak var store: DuplexSessionStore?
    @ObservationIgnored private weak var prefs: AppPreferences?
    @ObservationIgnored private var onOpenMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored private var onCaptureFrame: (@MainActor () -> Void)?
    @ObservationIgnored private var onSelectPresenceMode: (@MainActor (PresenceMode) -> Void)?
    @ObservationIgnored private var onConfirmAmbientReturn: (@MainActor () throws -> Void)?
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    private var surfaceID = SurfaceCatalog.defaultID
    private var accentID = ModelAccentCatalog.defaultID
    private var appearance: AppAppearance = .system

    init() {
        isAppActive = NSApp?.isActive ?? true
        lastForegroundMain = isAppActive && isMainWindowVisible
        let center = NotificationCenter.default
        appObservers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isAppActive = true
                self?.syncAutoPresence()
            }
        })
        appObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isAppActive = false
                self?.syncAutoPresence()
            }
        })
    }

    isolated deinit {
        observationToken &+= 1
        reminderSurfaceTask?.cancel()
        for observer in appObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func configure(
        store: DuplexSessionStore,
        prefs: AppPreferences? = nil,
        onOpenMainWindow: @escaping @MainActor () -> Void,
        onCaptureFrame: (@MainActor () -> Void)? = nil,
        onSelectPresenceMode: (@MainActor (PresenceMode) -> Void)? = nil,
        onConfirmAmbientReturn: (@MainActor () throws -> Void)? = nil
    ) {
        let storeChanged = self.store !== store || self.prefs !== prefs
        self.store = store
        if let prefs {
            self.prefs = prefs
            self.surfaceID = prefs.surfaceID
            self.accentID = prefs.accentID
            self.appearance = prefs.appearance
        }
        self.onOpenMainWindow = onOpenMainWindow
        if let onCaptureFrame { self.onCaptureFrame = onCaptureFrame }
        if let onSelectPresenceMode { self.onSelectPresenceMode = onSelectPresenceMode }
        if let onConfirmAmbientReturn { self.onConfirmAmbientReturn = onConfirmAmbientReturn }
        refreshPanelContent(rebuildRoot: storeChanged)
        if storeChanged {
            startStoreObservation()
        }
        syncAutoPresence()
    }

    func configure(
        store: DuplexSessionStore,
        prefs: AppPreferences,
        workspace: MacWorkspaceController,
        openMainWindow: @escaping @MainActor () -> Void,
        onError: (@MainActor (String) -> Void)? = nil
    ) {
        let captureAndDeliver: @MainActor () -> Void = {
            Task {
                do {
                    if try await workspace.captureFromHUD() {
                        openMainWindow()
                    }
                } catch is CancellationError {
                } catch {
                    onError?(error.localizedDescription)
                }
            }
        }
        let selectPresence: @MainActor (PresenceMode) -> Void = { [weak self] mode in
            workspace.selectPresenceMode(mode, companion: self)
        }
        let confirmAmbientReturn: @MainActor () throws -> Void = { [weak self] in
            try workspace.confirmReturnToContinuousAmbient()
            self?.noteExplicitPresenceModeChange(.continuousAmbient)
        }
        configure(
            store: store,
            prefs: prefs,
            onOpenMainWindow: openMainWindow,
            onCaptureFrame: captureAndDeliver,
            onSelectPresenceMode: selectPresence,
            onConfirmAmbientReturn: confirmAmbientReturn
        )
    }

    func updateTheme(surfaceID: String, accentID: String, appearance: AppAppearance) {
        self.surfaceID = surfaceID
        self.accentID = accentID
        self.appearance = appearance
        panel?.appearance = appearance.nsAppearance
    }

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        syncAutoPresence()
    }

    /// Gently surfaces the HUD when a reminder fires while the user is at the desk and outside the main window.
    /// Never surfaces when away from desk or locked (those deliver via system notifications instead).
    func surfaceForReminderTrigger() {
        guard let store, !store.isScreenLocked, !store.isAppLocked, !store.deskPresence.isAway else { return }
        dismissedByUserForCurrentActivity = false
        reminderSurfaceActive = true
        reminderSurfaceTask?.cancel()
        reminderSurfaceTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self else { return }
            self.reminderSurfaceActive = false
            self.syncAutoPresence()
        }
        syncAutoPresence()
    }

    /// Clears prior dismissal when the user explicitly enters continuous ambient presence.
    func noteExplicitPresenceModeChange(_ mode: PresenceMode) {
        if mode == .continuousAmbient {
            dismissedByUserForCurrentActivity = false
        }
        syncAutoPresence()
    }

    func syncAutoPresence() {
        guard let store else { return }
        let foregroundMain = isAppActive && isMainWindowVisible
        let leftForegroundMain = lastForegroundMain && !foregroundMain
        lastForegroundMain = foregroundMain

        // I8: Never display the HUD while screen-locked or app-locked.
        if store.isScreenLocked || store.isAppLocked {
            if isVisible { hide(byUser: false) }
            return
        }

        let isLive = store.isLiveNonEnded
        let isContinuousAmbient = store.presenceMode == .continuousAmbient &&
            !store.requiresManualPresenceResume &&
            !store.isYieldedForAudioContention
        let isActiveSpeechOrReply = store.isGeneratingTurn ||
            store.turnState == .responding ||
            store.turnState == .overlap ||
            store.pushToTalk.isActive
        let hasTriggeredReminder = !store.deskPresence.isAway && (
            reminderSurfaceActive ||
            !store.activeDueReminderOverlays.isEmpty ||
            store.reminders.items.contains { $0.status == .triggered }
        )

        let hasLiveL1Guard = autoShowInBackground && isLive
        let hasAmbientOrSpeechTrigger = autoShowInBackground && (isContinuousAmbient || isActiveSpeechOrReply)
        let hasAutoTrigger = hasLiveL1Guard || hasAmbientOrSpeechTrigger || hasTriggeredReminder

        if !hasAutoTrigger {
            dismissedByUserForCurrentActivity = false
        } else if leftForegroundMain && isLive {
            // L1 guard: blurring, minimizing, or closing the main window during a live call always surfaces the capsule.
            dismissedByUserForCurrentActivity = false
        }

        if hasAutoTrigger && !foregroundMain {
            if !dismissedByUserForCurrentActivity && !isVisible {
                // Card-first: open expanded when surfacing for a due reminder so the card is immediately actionable.
                show(expanded: hasTriggeredReminder, summonedByUser: false)
            } else if hasTriggeredReminder && !isExpanded {
                isExpanded = true
                refreshPanelFrame()
            }
        } else if !pinnedByUser && isVisible {
            hide(byUser: false)
        }

        syncSpaceBehavior()
    }

    func toggle() {
        if isVisible {
            hide(byUser: true)
        } else {
            show(summonedByUser: true)
        }
    }

    func show(expanded: Bool? = nil, summonedByUser: Bool = true) {
        if let expanded { isExpanded = expanded }
        if summonedByUser {
            pinnedByUser = true
            explicitlySummoned = true
            dismissedByUserForCurrentActivity = false
        } else {
            explicitlySummoned = false
        }
        let panel = ensurePanel()
        syncSpaceBehavior()
        refreshPanelFrame()
        clampFrameToVisibleScreen(panel)
        panel.orderFrontRegardless()
        isVisible = true
    }

    func hide(byUser: Bool = true) {
        pinnedByUser = false
        explicitlySummoned = false
        if byUser {
            dismissedByUserForCurrentActivity = true
            reminderSurfaceActive = false
            reminderSurfaceTask?.cancel()
        }
        panel?.orderOut(nil)
        isVisible = false
    }

    func syncSpaceBehavior() {
        guard let panel else { return }
        let capturing = (store?.hardwareCapture.isAnyCapturing ?? false) || (store?.isActivelyCapturing ?? false)
        if capturing || explicitlySummoned || reminderSurfaceActive {
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        } else {
            panel.collectionBehavior = [.moveToActiveSpace]
        }
    }

    private func startStoreObservation() {
        observationToken &+= 1
        let token = observationToken
        observeNextStoreChange(token: token)
    }

    private func observeNextStoreChange(token: UInt64) {
        guard observationToken == token, let store else { return }
        withObservationTracking {
            _ = store.presenceMode
            _ = store.isLiveNonEnded
            _ = store.hardwareCapture
            _ = store.isActivelyCapturing
            _ = store.turnState
            _ = store.isGeneratingTurn
            _ = store.pushToTalk.isActive
            _ = store.isScreenLocked
            _ = store.isAppLocked
            _ = store.requiresManualPresenceResume
            _ = store.isYieldedForAudioContention
            _ = store.deskPresence
            _ = store.reminders.items
            _ = store.overlays.cards
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationToken == token else { return }
                self.syncAutoPresence()
                self.observeNextStoreChange(token: token)
            }
        }
    }

    private func schedulePanelFrameRefresh() {
        guard !panelFrameRefreshScheduled else { return }
        panelFrameRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panelFrameRefreshScheduled = false
            self.refreshPanelFrame()
        }
    }

    func refreshPanelFrame() {
        guard let panel else { return }
        let previous = panel.frame
        panel.layoutIfNeeded()
        if let fitting = hostingView?.fittingSize, fitting.width > 10, fitting.height > 10 {
            if fitting.width.rounded() == previous.width.rounded(),
               fitting.height.rounded() == previous.height.rounded() {
                return
            }
            panel.setFrame(
                NSRect(x: previous.maxX - fitting.width, y: previous.maxY - fitting.height, width: fitting.width, height: fitting.height),
                display: true,
                animate: false
            )
            clampFrameToVisibleScreen(panel)
        }
    }

    private func clampFrameToVisibleScreen(_ panel: NSPanel) {
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        var frame = panel.frame
        guard frame.width > 0, frame.height > 0 else { return }
        let margin: CGFloat = 12
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - frame.width - margin)
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - frame.height - margin)
        let clampedX = min(maxX, max(minX, frame.origin.x))
        let clampedY = min(maxY, max(minY, frame.origin.y))
        if clampedX != frame.origin.x || clampedY != frame.origin.y {
            frame.origin = CGPoint(x: clampedX, y: clampedY)
            panel.setFrame(frame, display: true, animate: false)
        }
    }

    private func ensurePanel() -> CompanionFloatingPanel {
        if let panel { return panel }
        let created = CompanionFloatingPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.level = .floating
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.hidesOnDeactivate = false
        created.title = AppLS("Sidelamp 伴侣浮条")
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.appearance = appearance.nsAppearance

        let host = CompanionHostingView(rootView: makeRootView())
        host.sizingOptions = [.intrinsicContentSize]
        host.onIntrinsicSizeInvalidated = { [weak self] in
            self?.schedulePanelFrameRefresh()
        }
        created.contentView = host
        hostingView = host
        panel = created
        positionInitialFrame(created, host: host)
        return created
    }

    private func positionInitialFrame(_ panel: NSPanel, host: NSView) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panel.layoutIfNeeded()
        let fitting = host.fittingSize
        panel.setFrame(
            NSRect(x: visible.maxX - fitting.width - 28, y: visible.maxY - fitting.height - 22, width: fitting.width, height: fitting.height),
            display: true
        )
    }

    private func refreshPanelContent(rebuildRoot: Bool) {
        guard let panel, let hostingView else { return }
        panel.appearance = appearance.nsAppearance
        if rebuildRoot { hostingView.rootView = makeRootView() }
        syncSpaceBehavior()
        refreshPanelFrame()
    }

    private func makeRootView() -> CompanionPanelRootView {
        CompanionPanelRootView(controller: self, store: store, prefs: prefs)
    }

    fileprivate var currentSurfaceID: String { surfaceID }
    fileprivate var currentAccentID: String { accentID }
    fileprivate var currentAppearance: AppAppearance { appearance }
    fileprivate func openMainWindow() { onOpenMainWindow?() }
    fileprivate func invokeCaptureFrame() { onCaptureFrame?() }
    fileprivate var hasCaptureFrameHandler: Bool { onCaptureFrame != nil }
    fileprivate func invokeSelectPresenceMode(_ mode: PresenceMode) {
        if let onSelectPresenceMode {
            onSelectPresenceMode(mode)
        } else {
            store?.setPresenceMode(mode)
            noteExplicitPresenceModeChange(mode)
        }
    }
    fileprivate func invokeConfirmAmbientReturn() throws {
        if let onConfirmAmbientReturn {
            try onConfirmAmbientReturn()
        } else {
            try store?.confirmReturnToContinuousAmbient()
        }
    }
}

private struct CompanionPanelRootView: View {
    let controller: MacCompanionPanelController
    let store: DuplexSessionStore?
    let prefs: AppPreferences?

    var body: some View {
        if let store {
            CompanionHUDView(
                store: store,
                isExpanded: Binding(
                    get: { controller.isExpanded },
                    set: { next in
                        controller.isExpanded = next
                        controller.refreshPanelFrame()
                    }
                ),
                isPushToListen: prefs?.liveListenMode == "pushToListen",
                onOpenMainWindow: { controller.openMainWindow() },
                onCloseHUD: { controller.hide(byUser: true) },
                onCaptureFrame: controller.hasCaptureFrameHandler ? { controller.invokeCaptureFrame() } : nil,
                onSelectPresenceMode: { controller.invokeSelectPresenceMode($0) },
                onConfirmAmbientReturn: { try controller.invokeConfirmAmbientReturn() }
            )
            .padding(12)
            .id(prefs?.appLanguage ?? .zhHans)
            .minicpmTheme(
                surfaceID: controller.currentSurfaceID,
                accentID: controller.currentAccentID,
                appearance: controller.currentAppearance
            )
            .environment(\.locale, prefs?.effectiveLocale ?? CoreL10n.effectiveLocale)
            .onChange(of: store.isActivelyCapturing) { _, _ in
                controller.syncSpaceBehavior()
            }
            .onChange(of: store.isLiveNonEnded) { _, _ in
                controller.syncAutoPresence()
            }
            .onChange(of: store.presenceMode) { _, _ in
                controller.syncAutoPresence()
            }
        }
    }
}

/// Reports SwiftUI ideal-size changes so the borderless HUD panel can follow its content.
private final class CompanionHostingView: NSHostingView<CompanionPanelRootView> {
    var onIntrinsicSizeInvalidated: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeInvalidated?()
    }
}

private final class CompanionFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
