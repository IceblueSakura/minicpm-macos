import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import Observation
import SwiftUI

/// Non-activating floating NSPanel hosting the simplified Status & Capture HUD capsule.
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
    private var isAppActive = true
    private var isMainWindowVisible = true

    @ObservationIgnored private var panel: CompanionFloatingPanel?
    @ObservationIgnored private var hostingView: CompanionHostingView?
    @ObservationIgnored private var panelFrameRefreshScheduled = false
    @ObservationIgnored private weak var store: DuplexSessionStore?
    @ObservationIgnored private weak var prefs: AppPreferences?
    @ObservationIgnored private var onOpenMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored private var onCaptureFrame: (@MainActor () -> Void)?
    @ObservationIgnored private var onAnnotateScreen: (@MainActor () -> Void)?
    @ObservationIgnored private var onLocalOCR: (@MainActor () -> Void)?
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    private var surfaceID = SurfaceCatalog.defaultID
    private var accentID = ModelAccentCatalog.defaultID
    private var appearance: AppAppearance = .system

    init() {
        isAppActive = NSApp?.isActive ?? true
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
        for observer in appObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func configure(
        store: DuplexSessionStore,
        prefs: AppPreferences? = nil,
        onOpenMainWindow: @escaping @MainActor () -> Void,
        onCaptureFrame: (@MainActor () -> Void)? = nil,
        onAnnotateScreen: (@MainActor () -> Void)? = nil,
        onLocalOCR: (@MainActor () -> Void)? = nil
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
        if let onAnnotateScreen { self.onAnnotateScreen = onAnnotateScreen }
        if let onLocalOCR { self.onLocalOCR = onLocalOCR }
        refreshPanelContent(rebuildRoot: storeChanged)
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
        configure(
            store: store,
            prefs: prefs,
            onOpenMainWindow: openMainWindow,
            onCaptureFrame: captureAndDeliver,
            onAnnotateScreen: captureAndDeliver,
            onLocalOCR: captureAndDeliver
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

    func syncAutoPresence() {
        let isLive = store?.isLiveNonEnded ?? false
        let foregroundMain = isAppActive && isMainWindowVisible
        if autoShowInBackground && isLive && !foregroundMain {
            if !isVisible {
                show(expanded: false, summonedByUser: false)
            }
        } else if !pinnedByUser && isVisible {
            hide()
        }
    }

    func toggle() {
        if isVisible { hide() } else { show(summonedByUser: true) }
    }

    func show(expanded: Bool? = nil, summonedByUser: Bool = true) {
        if let expanded { isExpanded = expanded }
        if summonedByUser {
            pinnedByUser = true
            explicitlySummoned = true
        } else {
            explicitlySummoned = false
        }
        let panel = ensurePanel()
        syncSpaceBehavior()
        refreshPanelFrame()
        panel.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        pinnedByUser = false
        explicitlySummoned = false
        panel?.orderOut(nil)
        isVisible = false
    }

    func syncSpaceBehavior() {
        guard let panel else { return }
        let capturing = store?.isActivelyCapturing ?? false
        if capturing || explicitlySummoned {
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        } else {
            panel.collectionBehavior = [.moveToActiveSpace]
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
        created.title = "Sideband 状态与捕获 HUD"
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
    fileprivate func invokeAnnotateScreen() { onAnnotateScreen?() }
    fileprivate var hasAnnotateScreenHandler: Bool { onAnnotateScreen != nil }
    fileprivate func invokeLocalOCR() { onLocalOCR?() }
    fileprivate var hasLocalOCRHandler: Bool { onLocalOCR != nil }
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
                onOpenMainWindow: { controller.openMainWindow() },
                onCloseHUD: { controller.hide() },
                onCaptureFrame: controller.hasCaptureFrameHandler ? { controller.invokeCaptureFrame() } : nil,
                onAnnotateScreen: controller.hasAnnotateScreenHandler ? { controller.invokeAnnotateScreen() } : nil,
                onLocalOCR: controller.hasLocalOCRHandler ? { controller.invokeLocalOCR() } : nil
            )
            .padding(12)
            .minicpmTheme(
                surfaceID: controller.currentSurfaceID,
                accentID: controller.currentAccentID,
                appearance: controller.currentAppearance
            )
            .onChange(of: store.isActivelyCapturing) { _, _ in
                controller.syncSpaceBehavior()
            }
            .onChange(of: store.isLiveNonEnded) { _, _ in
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
