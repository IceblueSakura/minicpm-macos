import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import Observation
import SwiftUI

/// Non-activating floating NSPanel hosting the Desktop Companion HUD.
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
    @ObservationIgnored private var hostingView: NSHostingView<CompanionPanelRootView>?
    @ObservationIgnored private weak var store: DuplexSessionStore?
    @ObservationIgnored private weak var prefs: AppPreferences?
    @ObservationIgnored private var onOpenMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored private var onOpenLocalRedaction: (@MainActor () -> Void)?
    @ObservationIgnored private var onOpenModelLibrary: (@MainActor () -> Void)?
    @ObservationIgnored private var onOpenPerformanceMonitor: (@MainActor () -> Void)?
    @ObservationIgnored private var onChooseModelDirectory: (@MainActor () -> Void)?
    @ObservationIgnored private var onQuickScreenshot: (@MainActor () -> Void)?
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    private var surfaceID = SurfaceCatalog.defaultID
    private var accentID = ModelAccentCatalog.defaultID
    private var appearance: AppAppearance = .system
    private var accentPreference: AccentPreference = .system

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
        onOpenLocalRedaction: (@MainActor () -> Void)? = nil,
        onOpenModelLibrary: (@MainActor () -> Void)? = nil,
        onOpenPerformanceMonitor: (@MainActor () -> Void)? = nil,
        onChooseModelDirectory: (@MainActor () -> Void)? = nil,
        onQuickScreenshot: (@MainActor () -> Void)? = nil
    ) {
        let storeChanged = self.store !== store || self.prefs !== prefs
        self.store = store
        if let prefs {
            self.prefs = prefs
            self.surfaceID = prefs.surfaceID
            self.accentID = prefs.accentID
            self.appearance = prefs.appearance
            self.accentPreference = prefs.accentPreference
        }
        self.onOpenMainWindow = onOpenMainWindow
        if let onOpenLocalRedaction { self.onOpenLocalRedaction = onOpenLocalRedaction }
        if let onOpenModelLibrary { self.onOpenModelLibrary = onOpenModelLibrary }
        if let onOpenPerformanceMonitor { self.onOpenPerformanceMonitor = onOpenPerformanceMonitor }
        if let onChooseModelDirectory { self.onChooseModelDirectory = onChooseModelDirectory }
        if let onQuickScreenshot { self.onQuickScreenshot = onQuickScreenshot }
        refreshPanelContent(rebuildRoot: storeChanged)
        syncAutoPresence()
    }

    func updateTheme(surfaceID: String, accentID: String, appearance: AppAppearance, accentPreference: AccentPreference) {
        self.surfaceID = surfaceID
        self.accentID = accentID
        self.appearance = appearance
        self.accentPreference = accentPreference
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

    func pinExpandedForQuickChat() {
        pinnedByUser = true
        explicitlySummoned = true
        isExpanded = true
        syncSpaceBehavior()
        refreshPanelFrame()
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

    func refreshPanelFrame() {
        guard let panel else { return }
        let previous = panel.frame
        panel.layoutIfNeeded()
        if let fitting = hostingView?.fittingSize, fitting.width > 10, fitting.height > 10 {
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
            contentRect: NSRect(x: 0, y: 0, width: 436, height: 210),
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
        created.title = "Sideband 桌面伴侣"
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.appearance = appearance.nsAppearance

        let host = NSHostingView(rootView: makeRootView())
        host.sizingOptions = [.intrinsicContentSize]
        created.contentView = host
        hostingView = host
        panel = created
        positionInitialFrame(created)
        return created
    }

    private func positionInitialFrame(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panel.layoutIfNeeded()
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: 436, height: 210)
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
    fileprivate var currentAccentPreference: AccentPreference { accentPreference }
    fileprivate func openMainWindow() { onOpenMainWindow?() }
    fileprivate func openLocalRedaction() { onOpenLocalRedaction?() }
    fileprivate func openModelLibrary() { onOpenModelLibrary?() }
    fileprivate func openPerformanceMonitor() { onOpenPerformanceMonitor?() }
    fileprivate func chooseModelDirectory() { onChooseModelDirectory?() }
    fileprivate var hasLocalRedactionHandler: Bool { onOpenLocalRedaction != nil }
    fileprivate var hasPerformanceMonitorHandler: Bool { onOpenPerformanceMonitor != nil }
    fileprivate func invokeQuickScreenshot() { onQuickScreenshot?() }
    fileprivate var hasQuickScreenshotHandler: Bool { onQuickScreenshot != nil }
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
                onQuickScreenshot: controller.hasQuickScreenshotHandler ? { controller.invokeQuickScreenshot() } : nil,
                onIntrinsicSizeChanged: { controller.refreshPanelFrame() },
                onOpenLocalRedaction: controller.hasLocalRedactionHandler ? { controller.openLocalRedaction() } : nil,
                onExpandDraftToMain: { text, isTemp in
                    if !store.isLiveNonEnded, !store.isGeneratingTurn {
                        try? store.createNewConversation(isTemporary: isTemp)
                        if !text.isEmpty { store.draftText = text }
                    }
                    controller.openMainWindow()
                },
                onAppendDraftToCurrent: { text in
                    if !text.isEmpty {
                        store.draftText = store.draftText.isEmpty ? text : "\(store.draftText)\n\(text)"
                    }
                    controller.openMainWindow()
                },
                onEndLiveAndNewQuickChat: {
                    controller.pinExpandedForQuickChat()
                    Task { await store.endLiveSession() }
                },
                onChooseModelDirectory: { controller.chooseModelDirectory() },
                onOpenModelLibrary: { controller.openModelLibrary() },
                onOpenPerformanceMonitor: controller.hasPerformanceMonitorHandler ? { controller.openPerformanceMonitor() } : nil,
                idleAutoUnloadMinutes: prefs?.idleAutoUnloadMinutes ?? 30
            )
            .padding(12)
            .minicpmTheme(
                surfaceID: controller.currentSurfaceID,
                accentID: controller.currentAccentID,
                appearance: controller.currentAppearance,
                accentPreference: controller.currentAccentPreference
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

private final class CompanionFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
