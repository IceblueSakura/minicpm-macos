import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public struct ModelInlinePill: View {
    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    private let action: () -> Void

    public init(store: DuplexSessionStore, action: @escaping () -> Void) {
        self.store = store
        self.action = action
    }

    public var body: some View {
        let model = store.selectedModel
        let resident = store.residentModelIDs.contains(model.id)
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: model.family.symbolName)
                Text(model.displayName).lineLimit(1)
                Circle().fill(resident ? theme.jade : theme.ink3).frame(width: 6, height: 6)
                Text("⌘K").monospaced().foregroundStyle(theme.ink3).accessibilityHidden(true)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.isLiveNonEnded ? theme.ink3 : theme.ink)
        .background(theme.raised, in: .capsule)
        .overlay { Capsule().strokeBorder(theme.line, lineWidth: 1).allowsHitTesting(false) }
        .keyboardShortcut("k", modifiers: .command)
        .disabled(store.isLiveNonEnded)
        .accessibilityLabel("切换模型：\(model.displayName)")
        .accessibilityValue(resident ? "已就绪" : "未加载")
        .help(store.isLiveNonEnded ? "结束实时会话后才能切换模型" : "切换模型 (⌘K)")
    }
}

public struct ModelSwitcherSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.minicpmTheme) private var theme
    @State private var switchingID: String?
    @State private var failure: String?
    private let store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void

    public init(store: DuplexSessionStore, onChooseModelDirectory: @escaping () -> Void) {
        self.store = store
        self.onChooseModelDirectory = onChooseModelDirectory
    }

    private var supportedModels: [ModelProfile] {
        store.availableModels.filter(isEngineSupported)
    }

    private var unavailableModels: [ModelProfile] {
        store.availableModels.filter { !isEngineSupported($0) }
    }

    private func isEngineSupported(_ profile: ModelProfile) -> Bool {
        let workload = primaryWorkload(for: profile)
        return store.capabilities.engine.contains(workload) && store.capabilities.platformVerified.contains(workload)
    }

    private func primaryWorkload(for profile: ModelProfile) -> RuntimeCapability {
        switch profile.family {
        case .omniDuplex: .liveVoice
        case .textCode: .turnBasedText
        case .visionDocs: .turnBasedVisionDocs
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("切换本机模型").font(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .disabled(switchingID != nil)
            }
            Text("切换模型会保留当前对话、草稿和附件。内存占用为估算值。")
                .font(.callout).foregroundStyle(theme.ink2)
            SimulationMemoryPicker(store: store, actualLabel: "实际内存")
                .frame(maxWidth: 250, alignment: .leading).disabled(switchingID != nil)
                .onChange(of: store.simulatedMemoryCapGiB) { failure = nil }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !supportedModels.isEmpty {
                        sectionHeader("当前引擎可用")
                        ForEach(supportedModels) { profile in
                            InstrumentHairline()
                            modelRow(profile, available: true)
                        }
                        InstrumentHairline()
                    }
                    if !unavailableModels.isEmpty {
                        sectionHeader("暂未接入当前引擎")
                            .padding(.top, supportedModels.isEmpty ? 0 : 14)
                        ForEach(unavailableModels) { profile in
                            InstrumentHairline()
                            modelRow(profile, available: false)
                        }
                        InstrumentHairline()
                    }
                }
            }
            .frame(maxHeight: 460)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(theme.ink).accessibilityAddTraits(.updatesFrequently)
            }
            if store.capabilities.allows(.localDirectoryImport), store.selectedModel.id == ModelCatalog.omni45.id {
                Button("选择本地模型目录…", systemImage: "folder") {
                    dismiss()
                    onChooseModelDirectory()
                }
                .disabled(switchingID != nil || store.isGeneratingTurn || !store.canReloadOrStartModel)
            }
        }
        .padding(22)
        .frame(width: 590)
        .foregroundStyle(theme.ink)
        .background(theme.surface)
        .interactiveDismissDisabled(switchingID != nil)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(theme.ink2)
            .padding(.bottom, 6)
    }

    @ViewBuilder
    private func modelRow(_ profile: ModelProfile, available: Bool) -> some View {
        let fit = store.memoryFit(for: profile)
        let resident = store.residentModelIDs.contains(profile.id)
        let selected = store.selectedModel.id == profile.id
        let rowContent = HStack(spacing: 12) {
            Image(systemName: profile.family.symbolName).foregroundStyle(theme.ink2).frame(width: 24)
            VStack(alignment: .leading, spacing: 5) {
                Text(profile.displayName).font(.callout.weight(.semibold))
                Text(profile.summary).font(.caption).foregroundStyle(theme.ink2)
                if store.showsTechInfo {
                    Text("\(profile.parameterLabel) · \(profile.quantizationLabel)")
                        .font(.caption2).monospacedDigit().foregroundStyle(theme.ink3)
                }
                HStack(spacing: 5) {
                    if profile.capabilities.contains(.liveVoice) { chip("实时语音") }
                    if profile.capabilities.contains(.turnBasedVisionDocs) { chip("看图与文档") }
                    if profile.family == .textCode { chip("长文本") }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                if available {
                    Label(resident ? "已就绪" : "未加载", systemImage: resident ? "circle.fill" : "circle")
                        .foregroundStyle(resident ? theme.jade : theme.ink2)
                    Text(InstrumentText.gib(fit.estimatedTotalBytes)).monospacedDigit()
                    MemoryFitBadge(fit: fit)
                } else {
                    chip("待接入")
                    Text(InstrumentText.gib(fit.estimatedTotalBytes)).monospacedDigit().foregroundStyle(theme.ink3)
                }
            }
            .font(.caption)
            ZStack {
                if switchingID == profile.id { ProgressView().controlSize(.small) }
                else if selected { Image(systemName: "checkmark").foregroundStyle(theme.jade) }
            }
            .frame(width: 18)
        }
        .padding(.horizontal, 8).padding(.vertical, 9)
        .background(selected ? theme.raised : Color.clear)
        .contentShape(Rectangle())

        if available {
            Button { switchModel(profile) } label: { rowContent }
                .buttonStyle(.plain)
                .disabled(switchingID != nil || !store.canReloadOrStartModel)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(profile.summary)
        } else {
            rowContent
                .opacity(0.62)
                .accessibilityHint("当前引擎暂未接入此模型；可通过 -sim 启动参数预览")
        }
    }

    private func chip(_ label: String) -> some View {
        Text(label).font(.caption2).foregroundStyle(theme.ink2)
            .padding(.horizontal, 6).padding(.vertical, 2).background(theme.sunken, in: .capsule)
    }

    private func switchModel(_ profile: ModelProfile) {
        let workload = primaryWorkload(for: profile)
        let fit = store.memoryFit(for: profile)
        guard fit.level == .fits || fit.level == .tight else { failure = fit.summaryText; return }
        guard store.capabilities.engine.contains(workload), store.capabilities.platformVerified.contains(workload) else {
            failure = "当前推理引擎或设备尚不支持 \(profile.displayName)。"
            return
        }
        // The directory-only Omni adapter has no catalog loader for a nonresident model.
        if profile.family == .omniDuplex, !store.capabilities.engine.contains(.turnBasedText),
           !store.residentModelIDs.contains(profile.id) {
            failure = "请先选择本地模型目录以载入模型。"
            return
        }
        failure = nil
        switchingID = profile.id
        Task {
            defer { switchingID = nil }
            do {
                try await store.switchModel(to: profile)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}
