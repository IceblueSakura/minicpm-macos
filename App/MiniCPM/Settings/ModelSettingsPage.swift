import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct ModelSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var switchingID: String?

    @Bindable var store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let onChooseModelDirectory: () -> Void
    let onLoadSavedModel: () -> Void
    let onReloadModel: () -> Void
    let onUnloadModel: () -> Void
    let onReportError: (String) -> Void

    private var isSimulation: Bool { store.runtime is SimulationRuntime }

    private var supportedModels: [ModelProfile] {
        store.availableModels.filter(isEngineSupported)
    }

    private var unavailableModels: [ModelProfile] {
        store.availableModels.filter { !isEngineSupported($0) }
    }

    private var bundleStatusText: String {
        if store.pendingReloadRequired { return "需重载" }
        switch store.bundleState {
        case .unloaded: return "未加载"
        case .loading(let stage, _): return RuntimeCopy.loadingStage(stage, technical: store.showsTechInfo)
        case .loaded: return "已就绪"
        case .unloading: return "释放中"
        case .quarantined(_, let waiting): return waiting ? "正在重置服务" : "服务已重置"
        case .failed: return "加载失败"
        }
    }

    var body: some View {
        Form {
            currentSlotSection
            if !isSimulation {
                savedDirectorySection
            }
            catalogSection
            presetSection
        }
        .formStyle(.grouped)
    }

    private var currentSlotSection: some View {
        Section {
            LabeledContent("当前模型") {
                Text(store.selectedModel.displayName)
                    .fontWeight(.medium)
            }
            LabeledContent("角色分工") {
                Text(store.selectedModel.family.roleTitle)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("槽位状态") {
                Text(bundleStatusText)
                    .foregroundStyle(store.isModelLoaded ? theme.jade : .secondary)
            }
            if let helperBytes = store.footprint.helperBytes {
                LabeledContent(store.showsTechInfo ? "引擎内存 (Helper)" : "引擎内存占用") {
                    Text(InstrumentText.gib(helperBytes))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                if store.capabilities.allows(.localDirectoryImport) {
                    Button("选择本地模型目录…", action: onChooseModelDirectory)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if !isSimulation, savedModels.savedInfo != nil, !store.isModelLoaded {
                    Button("一键载入上次目录", action: onLoadSavedModel)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if store.isModelLoaded || store.pendingReloadRequired {
                    Button("立即重载", action: onReloadModel)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if store.isModelLoaded {
                    Button("释放模型内存", action: onUnloadModel)
                        .disabled(!store.canModifyLoadedModel)
                }
            }
        } header: {
            Text("当前运行槽位")
        } footer: {
            Text(store.isLiveNonEnded
                 ? "实时通话进行中，模型槽位已锁定；结束后可切换、重载或释放内存。"
                 : "这台设备同一时间保持单个活跃模型槽位，切出后可用“释放模型内存”归还统一内存。")
        }
    }

    private var savedDirectorySection: some View {
        Section {
            if let info = savedModels.savedInfo {
                LabeledContent("已保存文件夹") {
                    Text(info.folderName)
                        .foregroundStyle(.secondary)
                }
                if store.showsTechInfo {
                    LabeledContent("模型文件") {
                        Text(info.modelFilename)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    Button("更换目录…", action: onChooseModelDirectory)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                    Button("清除已保存目录", role: .destructive) {
                        savedModels.clear()
                    }
                    .foregroundStyle(theme.cinnabar)
                    .tint(theme.cinnabar)
                }
            } else {
                Text("尚未保存本地模型目录。导入并通过校验后会记住只读文件夹权限，便于下次一键载入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("已记住的本地模型目录")
        }
    }

    private var catalogSection: some View {
        Section {
            if isSimulation {
                SimulationMemoryPicker(store: store, actualLabel: "实际内存")
            }
            ForEach(supportedModels) { profile in
                catalogRow(profile, available: true)
            }
            ForEach(unavailableModels) { profile in
                catalogRow(profile, available: false)
            }
        } header: {
            Text("本机模型清单与内存适配")
        } footer: {
            Text("标记“待接入”的专才模型当前推理引擎尚未实现；可通过 -sim 启动参数预览完整多模型交互体验。")
        }
    }

    @ViewBuilder
    private func catalogRow(_ profile: ModelProfile, available: Bool) -> some View {
        let fit = store.memoryFit(for: profile)
        let selected = store.selectedModel.id == profile.id
        let resident = store.residentModelIDs.contains(profile.id)

        HStack(spacing: 10) {
            Image(systemName: profile.family.symbolName)
                .foregroundStyle(available ? theme.ink2 : theme.ink3)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.displayName)
                        .fontWeight(selected ? .semibold : .regular)
                    if !available {
                        Text("待接入")
                            .font(.caption2)
                            .foregroundStyle(theme.ink2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.sunken, in: .capsule)
                    } else if resident {
                        Text("已就绪")
                            .font(.caption2)
                            .foregroundStyle(theme.jade)
                    }
                }
                Text(profile.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if store.showsTechInfo {
                    Text("\(profile.parameterLabel) · \(profile.quantizationLabel)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(InstrumentText.gib(fit.estimatedTotalBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(available ? .primary : .secondary)
                MemoryFitBadge(fit: fit)
            }

            Group {
                if available {
                    if switchingID == profile.id {
                        ProgressView().controlSize(.small)
                    } else if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(theme.jade)
                    } else {
                        Button("切换") {
                            switchModel(profile)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(switchingID != nil || store.isLiveNonEnded || !store.canReloadOrStartModel)
                    }
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: 56, alignment: .trailing)
        }
        .opacity(available ? 1 : 0.65)
    }

    private var presetSection: some View {
        let modified = store.params.modifiedCount(comparedTo: store.preset)
        return Section {
            Picker("运行方式", selection: Binding(
                get: { store.preset },
                set: { store.applyPreset($0) }
            )) {
                Text("省电").tag(RunPreset.powerSave)
                Text("均衡").tag(RunPreset.balanced)
                Text("细致").tag(RunPreset.detailed)
            }
            .pickerStyle(.segmented)

            if modified > 0 {
                HStack {
                    Text("自定义 · 已调整 \(modified) 项")
                        .font(.caption)
                        .foregroundStyle(theme.amber)
                    Spacer()
                    Button("恢复预设默认") {
                        store.resetTuningToPreset()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        } header: {
            Text("运行方式")
        } footer: {
            Text(presetFooterText)
        }
    }

    private var presetFooterText: String {
        switch store.preset {
        case .powerSave: "省电模式：更短的对话记忆窗口与更克制的开口倾向。"
        case .balanced: "均衡模式：面向大多数日常任务的推荐默认配置。"
        case .detailed: "细致模式：更长上下文记忆与更完整的表达。"
        }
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

    private func switchModel(_ profile: ModelProfile) {
        let fit = store.memoryFit(for: profile)
        guard fit.level == .fits || fit.level == .tight else {
            onReportError(fit.summaryText)
            return
        }
        if profile.family == .omniDuplex, !store.capabilities.engine.contains(.turnBasedText),
           !store.residentModelIDs.contains(profile.id) {
            onReportError("请先通过“选择本地模型目录…”导入模型文件。")
            return
        }
        switchingID = profile.id
        Task {
            defer { switchingID = nil }
            do {
                try await store.switchModel(to: profile)
            } catch {
                onReportError(error.localizedDescription)
            }
        }
    }
}
