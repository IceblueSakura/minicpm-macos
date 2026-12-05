import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// The main conversation surface; window and Inspector ownership remain with the app shell.
public struct LiveWorkspaceView: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var showsModelSwitcher = false
    @State private var failure: String?
    private let store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void
    private let onToggleCompanionHUD: () -> Void
    private let onOpenModelSwitcher: (() -> Void)?
    private let onOpenPerformanceMonitor: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        onChooseModelDirectory: @escaping () -> Void,
        onToggleCompanionHUD: @escaping () -> Void,
        onOpenModelSwitcher: (() -> Void)? = nil,
        onOpenPerformanceMonitor: (() -> Void)? = nil
    ) {
        self.store = store
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onToggleCompanionHUD = onToggleCompanionHUD
        self.onOpenModelSwitcher = onOpenModelSwitcher
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
    }

    public var body: some View {
        VStack(spacing: 0) {
            quietBar
            InstrumentHairline()
            ScrollView {
                LiveConversationTimeline(store: store, onChooseModelDirectory: onChooseModelDirectory,
                                         onToggleCompanionHUD: onToggleCompanionHUD, onOpenModelSwitcher: openModelSwitcher)
                    .padding(24)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 10) {
                if !store.isLiveNonEnded {
                    CapabilityGapBanner(store: store) { failure = $0 }
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(theme.ink2)
                }
                if store.isLiveNonEnded {
                    liveControls
                } else {
                    TurnComposerView(store: store) { failure = $0 }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .minicpmPaperBackground()
        .sheet(isPresented: $showsModelSwitcher) {
            ModelSwitcherSheet(store: store, onChooseModelDirectory: onChooseModelDirectory)
        }
    }

    private var quietBar: some View {
        HStack(spacing: 10) {
            ModelInlinePill(store: store, action: openModelSwitcher)
            Spacer(minLength: 8)
            Label(privacyLabel, systemImage: "shield")
                .font(.caption).foregroundStyle(theme.ink2).lineLimit(1).help(privacyLabel)
            if let onOpenPerformanceMonitor {
                Button(action: onOpenPerformanceMonitor) {
                    Label("打开性能监测窗", systemImage: "chart.xyaxis.line").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain).foregroundStyle(theme.ink2)
                .help("打开性能监测窗 (⌥⌘P)")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private var privacyLabel: String {
        switch store.privacyStatement {
        case .onDevice: "本机处理 · 不离开设备"
        case .onDeviceBackedUp: "本机处理 · 已开启备份"
        case .remoteNotSet: "远程地址未设置"
        case .offlineBlocksRemote: "离线模式 · 已阻止远程处理"
        case .sendingTo(let host): "远程处理 · \(host)"
        }
    }

    private var liveControls: some View {
        HStack(spacing: 8) {
            Button("停下回应") { runLiveAction { try await store.interruptResponse() } }
                .buttonStyle(.bordered)
            Button(store.forceListen ? "取消先听我说" : "先听我说") {
                runLiveAction { try await store.setForceListen(!store.forceListen) }
            }
            .buttonStyle(.bordered)
            Button(store.micOn ? "静音麦" : "取消静音") { store.setMicMuted(store.micOn) }
                .buttonStyle(.bordered)
            Spacer()
            Button("结束会话") { Task { await store.endLiveSession() } }
                .font(.callout.weight(.semibold))
                .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay {
            if store.isActivelyCapturing {
                RoundedRectangle(cornerRadius: 18).strokeBorder(theme.cinnabar.opacity(0.6), lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
        }
    }

    private func openModelSwitcher() {
        guard !store.isLiveNonEnded else { return }
        failure = nil
        if let onOpenModelSwitcher { onOpenModelSwitcher() }
        else { showsModelSwitcher = true }
    }

    private func runLiveAction(_ action: @escaping @MainActor () async throws -> Void) {
        failure = nil
        Task {
            do { try await action() } catch { failure = storeActionMessage(error) }
        }
    }
}
