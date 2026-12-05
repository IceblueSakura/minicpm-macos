import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// The main conversation surface; window and Inspector ownership remain with the app shell.
public struct LiveWorkspaceView: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var showsModelSwitcher = false
    @State private var failure: String?
    @State private var liveTextDraft = ""
    @State private var isSendingLiveText = false
    @State private var isSendingHDFrame = false
    @State private var hdFrameTask: Task<Void, Never>?
    private let store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void
    private let onToggleCompanionHUD: () -> Void
    private let onOpenModelSwitcher: (() -> Void)?
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let onCaptureHDScreenFrame: (() async throws -> Data)?
    private let onChooseHDImageFrame: (() async throws -> Data)?

    public init(
        store: DuplexSessionStore,
        onChooseModelDirectory: @escaping () -> Void,
        onToggleCompanionHUD: @escaping () -> Void,
        onOpenModelSwitcher: (() -> Void)? = nil,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onCaptureHDScreenFrame: (() async throws -> Data)? = nil,
        onChooseHDImageFrame: (() async throws -> Data)? = nil
    ) {
        self.store = store
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onToggleCompanionHUD = onToggleCompanionHUD
        self.onOpenModelSwitcher = onOpenModelSwitcher
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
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
                    LiveControlsBar(
                        store: store,
                        liveTextDraft: $liveTextDraft,
                        isSendingLiveText: $isSendingLiveText,
                        isSendingHDFrame: $isSendingHDFrame,
                        onCaptureHDScreenFrame: onCaptureHDScreenFrame,
                        onChooseHDImageFrame: onChooseHDImageFrame,
                        onFailure: { failure = $0 }
                    )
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

    private func openModelSwitcher() {
        guard !store.isLiveNonEnded else { return }
        failure = nil
        if let onOpenModelSwitcher { onOpenModelSwitcher() }
        else { showsModelSwitcher = true }
    }
}

private struct LiveControlsBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    @Binding var liveTextDraft: String
    @Binding var isSendingLiveText: Bool
    @Binding var isSendingHDFrame: Bool
    let onCaptureHDScreenFrame: (() async throws -> Data)?
    let onChooseHDImageFrame: (() async throws -> Data)?
    let onFailure: (String?) -> Void
    @State private var hdFrameTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            if store.capabilities.allows(.duplexTextInject) {
                HStack(spacing: 8) {
                    TextField("通话中发文字补充…", text: $liveTextDraft)
                        .textFieldStyle(.plain)
                        .onSubmit(sendLiveText)
                    Button("发送", action: sendLiveText)
                        .buttonStyle(.bordered)
                        .disabled(!canSendLiveText)
                }
                InstrumentHairline()
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    voiceControls
                    liveFrameControls
                    Spacer(minLength: 8)
                    endLiveButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { voiceControls }
                    HStack(spacing: 8) {
                        liveFrameControls
                        Spacer(minLength: 8)
                        endLiveButton
                    }
                }
            }
        }
        .controlSize(.small)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay {
            if store.isActivelyCapturing {
                RoundedRectangle(cornerRadius: 18).strokeBorder(theme.cinnabar.opacity(0.6), lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
        }
        .onDisappear { hdFrameTask?.cancel() }
    }

    @ViewBuilder
    private var voiceControls: some View {
        Button("停下回应") { runLiveAction { try await store.interruptResponse() } }
            .buttonStyle(.bordered)
        Button(store.forceListen ? "取消先听我说" : "先听我说") {
            runLiveAction { try await store.setForceListen(!store.forceListen) }
        }
        .buttonStyle(.bordered)
        Button(store.micOn ? "静音麦" : "取消静音") { store.setMicMuted(store.micOn) }
            .buttonStyle(.bordered)
    }

    @ViewBuilder
    private var liveFrameControls: some View {
        if store.lifecycle == .paused {
            Button("恢复会话") { runLiveAction { try await store.userResumeFromPause() } }
                .buttonStyle(.bordered)
        }
        let captureScreen = store.capabilities.allows(.screenSharing) ? onCaptureHDScreenFrame : nil
        if store.capabilities.allows(.visionStillFrame), captureScreen != nil || onChooseHDImageFrame != nil {
            let suffix = store.showsTechInfo ? "（最多 4 切片）" : ""
            Menu("发图看图") {
                if let captureScreen {
                    Button("截取当前屏幕\(suffix)", systemImage: "macwindow") { sendHDFrame(using: captureScreen) }
                }
                if let onChooseHDImageFrame {
                    Button("选取本地图片\(suffix)", systemImage: "photo") { sendHDFrame(using: onChooseHDImageFrame) }
                }
            }
            .fixedSize()
            .disabled(store.lifecycle != .active || isSendingHDFrame || isSendingLiveText)
        }
    }

    private var endLiveButton: some View {
        Button("结束会话") { Task { await store.endLiveSession() } }
            .font(.callout.weight(.semibold))
            .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
    }

    private var canSendLiveText: Bool {
        store.lifecycle == .active && !isSendingLiveText && !isSendingHDFrame &&
            !liveTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendLiveText() {
        guard canSendLiveText else { return }
        let draft = liveTextDraft
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isSendingLiveText = true
        runLiveAction {
            defer { isSendingLiveText = false }
            try await store.injectDuplexText(text)
            if liveTextDraft == draft { liveTextDraft = "" }
        }
    }

    private func sendHDFrame(using acquireJPEG: @escaping () async throws -> Data) {
        guard store.lifecycle == .active, !isSendingHDFrame, !isSendingLiveText else { return }
        let draft = liveTextDraft
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = trimmed.isEmpty || !store.capabilities.allows(.duplexTextInject) ? nil : trimmed
        isSendingHDFrame = true
        hdFrameTask = runLiveAction {
            defer {
                isSendingHDFrame = false
                hdFrameTask = nil
            }
            try Task.checkCancellation()
            let jpeg = try await acquireJPEG()
            try Task.checkCancellation()
            try await store.sendHDVisionFrame(jpeg, maxSliceNums: 4, note: note)
            if note != nil, liveTextDraft == draft { liveTextDraft = "" }
        }
    }

    @discardableResult
    private func runLiveAction(_ action: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        onFailure(nil)
        return Task {
            do { try await action() } catch is CancellationError {} catch { onFailure(error.localizedDescription) }
        }
    }
}
