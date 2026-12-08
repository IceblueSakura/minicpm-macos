import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import SwiftUI

struct ModelSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var switchingID: String?
    @State private var savedDirectorySize: DirectorySize = .estimating
    @State private var showAdvancedParams = false
    @State private var simulatedDownloadProgress: [String: Double] = [:]
    @State private var simulatedPausedIDs: Set<String> = []
    @State private var simulatedVerifiedIDs: Set<String> = []

    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let onChooseModelDirectory: () -> Void
    let onLoadSavedModel: () -> Void
    let onReloadModel: () -> Void
    let onUnloadModel: () -> Void
    let onOpenPerformanceMonitor: () -> Void
    let onReportError: (String) -> Void

    private enum DirectorySize {
        case estimating, available(UInt64), unavailable

        var label: String {
            switch self {
            case .estimating: "正在估算磁盘体积…"
            case .available(let bytes): InstrumentText.disk(bytes)
            case .unavailable: "无法估算磁盘体积"
            }
        }
    }

    private static let auditedCapabilities: [(capability: RuntimeCapability, label: String)] = [
        (.liveVoice, "全双工实时语音"),
        (.visionStillFrame, "实时视觉画面与高清图片"),
        (.screenSharing, "看屏幕"),
        (.duplexTextInject, "通话中插入文字"),
        (.voiceCloning, "参考音色"),
        (.localDirectoryImport, "本地模型目录导入"),
        (.turnBasedText, "文字与长文专才"),
        (.turnBasedVisionDocs, "单工看图与文档")
    ]

    private var isSimulation: Bool { store.runtime is SimulationRuntime }

    private var supportedModels: [ModelProfile] {
        store.availableModels.filter(isEngineSupported)
    }

    private var unavailableModels: [ModelProfile] {
        store.availableModels.filter { !isEngineSupported($0) }
    }

    private var contextLengths: [Int] {
        let standard = [2048, 4096, 8192, 16384, 32768, 65536, 131072]
        return Set(standard.filter { $0 <= store.selectedModel.contextLengthMax } + [store.params.nCtx]).sorted()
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
            memoryAndPowerSection
            if !isSimulation {
                savedDirectorySection
            }
            catalogSection
            routingAndPresetSection
            collapsedAdvancedSection
        }
        .formStyle(.grouped)
    }

    private var currentSlotSection: some View {
        Section {
            LabeledContent("当前服务模型") {
                Text(store.selectedModel.displayName)
                    .fontWeight(.medium)
            }
            LabeledContent("能力角色") {
                Text(store.selectedModel.family.roleTitle)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("槽位状态") {
                Text(bundleStatusText)
                    .foregroundStyle(store.isModelLoaded ? theme.jade : .secondary)
            }
            if store.isModelLoaded {
                let profile = store.selectedModel
                LabeledContent("运行内存") {
                    Text(InstrumentText.modelMemoryLabel(for: profile, fit: store.memoryFit(for: profile), in: store))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                if store.capabilities.allows(.localDirectoryImport) {
                    Button("选择模型目录", action: onChooseModelDirectory)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if !isSimulation, savedModels.savedInfo != nil, !store.isModelLoaded {
                    Button("载入上次模型", action: onLoadSavedModel)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if store.isModelLoaded || store.pendingReloadRequired {
                    Button("立即重载", action: onReloadModel)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if store.isModelLoaded {
                    Button("释放内存", action: onUnloadModel)
                        .disabled(!store.canModifyLoadedModel)
                }
            }
        } header: {
            Text("当前模型")
        } footer: {
            Text(store.isLiveNonEnded
                 ? "实时通话中槽位已锁定，结束后可切换或释放。"
                 : "外部模型默认复制到托管目录（同卷 APFS 克隆，跨卷校验空间），不修改原文件。")
        }
    }

    private var memoryAndPowerSection: some View {
        Section {
            Picker("闲置自动释放内存", selection: $prefs.idleAutoUnloadMinutes) {
                Text("15 分钟").tag(15)
                Text("30 分钟（默认）").tag(30)
                Text("60 分钟").tag(60)
                Text("从不释放").tag(0)
            }
            Toggle("未接电源时切至省电档", isOn: $prefs.batteryPowerSaveOnUnplugged)
            Picker("外部模型导入方式", selection: $prefs.externalImportCopiesToManaged) {
                Text("复制到托管目录（推荐，同卷 APFS 克隆）").tag(true)
                Text("仅原地只读关联（不复制）").tag(false)
            }
            if !isSimulation {
                Toggle("启动时自动载入上次模型", isOn: $prefs.autoLoadLastModelOnLaunch)
            }
        } header: {
            Text("内存释放、导入与供电")
        } footer: {
            Text("超过设定时间无活跃会话时自动释放内存；离电省电默认关闭；外部导入默认同卷克隆至托管目录，绝不修改原文件。")
        }
    }

    private var savedDirectorySection: some View {
        Section {
            if let info = savedModels.savedInfo {
                LabeledContent("已保存文件夹") {
                    Text(info.folderName).foregroundStyle(.secondary)
                }
                LabeledContent("外部目录占用") {
                    Text(savedDirectorySize.label).monospacedDigit().foregroundStyle(.secondary)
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
                    Button("取消关联", role: .destructive) {
                        savedModels.clear()
                    }
                    .foregroundStyle(theme.cinnabar)
                    .tint(theme.cinnabar)
                }
            } else {
                Text("尚未导入外部模型目录。导入并通过校验后会优先复制到受管目录，空间不足时也可仅作只读安全书签关联。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("已记住的外部模型目录")
        }
        .task(id: savedModels.associationRevision) { await estimateSavedDirectorySize() }
    }

    private func estimateSavedDirectorySize() async {
        savedDirectorySize = .estimating
        guard savedModels.savedInfo != nil else { return }
        do {
            let directory = try savedModels.inventoryDirectoryURL()
            let bytes = try await LocalStorageInventory.estimateExternalDirectoryBytes(at: directory)
            if !Task.isCancelled { savedDirectorySize = .available(bytes) }
        } catch {
            if !Task.isCancelled { savedDirectorySize = .unavailable }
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
            Text("模型库")
        } footer: {
            Text("按设备内存评估可运行性；标记「待引擎支持后开放」的模型将在底层就绪后开放。")
        }
    }

    @ViewBuilder
    private func catalogRow(_ profile: ModelProfile, available: Bool) -> some View {
        let fit = store.memoryFit(for: profile)
        let selected = store.selectedModel.id == profile.id
        let resident = store.residentModelIDs.contains(profile.id)
        let needsSimulatedDownload = isSimulation && available && profile.family == .ocrDocs && !simulatedVerifiedIDs.contains(profile.id) && !selected
        let progress = simulatedDownloadProgress[profile.id]
        let isPaused = simulatedPausedIDs.contains(profile.id)

        HStack(spacing: 10) {
            Image(systemName: profile.family.symbolName)
                .foregroundStyle(available ? theme.ink2 : theme.ink3)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(profile.displayName)
                        .fontWeight(selected ? .semibold : .regular)
                    if let note = profile.availabilityNote {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(theme.amber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.amberSoft, in: .capsule)
                    } else if !available {
                        Text("待接入")
                            .font(.caption2)
                            .foregroundStyle(theme.ink2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.sunken, in: .capsule)
                    } else if resident {
                        Text("已驻留")
                            .font(.caption2)
                            .foregroundStyle(theme.jade)
                    } else if simulatedVerifiedIDs.contains(profile.id) {
                        Text("已校验")
                            .font(.caption2)
                            .foregroundStyle(theme.jade)
                    }
                }
                Text(profile.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let progress {
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                            .frame(maxWidth: 140)
                        Text(isPaused ? "已暂停 · \(Int(progress * 100))%" : "下载中 · \(Int(progress * 100))%（占位）")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(isPaused ? theme.amber : theme.ink2)
                    }
                    .padding(.top, 2)
                }
                if store.showsTechInfo {
                    Text("\(profile.family.roleTitle) · \(profile.parameterLabel) · \(profile.quantizationLabel)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(InstrumentText.modelMemoryLabel(for: profile, fit: fit, in: store))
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
                    } else if needsSimulatedDownload {
                        if progress != nil {
                            HStack(spacing: 4) {
                                Button(isPaused ? "继续" : "暂停") {
                                    if isPaused {
                                        simulatedPausedIDs.remove(profile.id)
                                        simulatedDownloadProgress[profile.id] = min(0.92, (simulatedDownloadProgress[profile.id] ?? 0.62) + 0.25)
                                    } else {
                                        simulatedPausedIDs.insert(profile.id)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("校验") {
                                    simulatedDownloadProgress.removeValue(forKey: profile.id)
                                    simulatedPausedIDs.remove(profile.id)
                                    simulatedVerifiedIDs.insert(profile.id)
                                }
                                .minicpmProminentPill()
                                .controlSize(.small)
                            }
                        } else {
                            Button("下载") {
                                simulatedDownloadProgress[profile.id] = 0.62
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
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
            .frame(minWidth: 56, alignment: .trailing)
        }
        .opacity(available ? 1 : 0.68)
    }

    private var routingAndPresetSection: some View {
        let modified = store.params.modifiedCount(comparedTo: store.preset)
        return Section {
            Picker("调度模式", selection: $prefs.routingMode) {
                Text("自动按任务路由").tag("auto")
                Text("锁定当前模型").tag("locked")
            }

            Toggle("文字回答默认启用深思", isOn: $prefs.defaultDeepThinking)

            Picker("运行方式", selection: Binding(
                get: { store.preset },
                set: { next in
                    store.applyPreset(next)
                    let target = store.params.listenProbScale
                    Task { await store.updateListenProbScale(target) }
                }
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
                        let target = store.params.listenProbScale
                        Task { await store.updateListenProbScale(target) }
                    }
                    .minicpmTextAction(theme.ink2)
                    .font(.caption)
                }
            }
        } header: {
            Text("调度与运行")
        } footer: {
            Text(presetFooterText)
        }
    }

    private var collapsedAdvancedSection: some View {
        let tech = store.showsTechInfo
        let unitLabel = tech ? "单元" : "秒"
        let fit = store.memoryFit(for: store.selectedModel)

        return Section("高级参数") {
            DisclosureGroup("展开高级参数（含实时 / 下次会话 / 需重载项）", isExpanded: $showAdvancedParams) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tech ? "实时生效 · 开口倾向 (listen_prob_scale)" : "实时生效 · 开口倾向")
                            Spacer()
                            Text(InstrumentText.number(store.params.listenProbScale))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { 2.5 - store.params.listenProbScale },
                                set: { raw in
                                    let target = ((2.5 - raw) * 10).rounded() / 10
                                    Task { await store.updateListenProbScale(target) }
                                }
                            ),
                            in: 0.5...2.0,
                            step: 0.1
                        )
                    }

                    Divider()

                    LabeledContent(tech ? "下次会话 · 开局先听 (startup_listen_units)" : "下次会话 · 开局先听") {
                        HStack(spacing: 8) {
                            Text("\(store.params.startupListenUnits) \(unitLabel)")
                                .monospacedDigit().foregroundStyle(.secondary)
                            Stepper("", value: Binding(
                                get: { store.params.startupListenUnits },
                                set: { next in store.updateTuningParams { $0.startupListenUnits = next } }
                            ), in: 0...10)
                            .labelsHidden()
                        }
                    }

                    LabeledContent(tech ? "下次会话 · 单段上限 (max_speak_tokens)" : "下次会话 · 单次发言长度") {
                        HStack(spacing: 8) {
                            Text("\(store.params.maxSpeakTokensPerChunk) token")
                                .monospacedDigit().foregroundStyle(.secondary)
                            Stepper("", value: Binding(
                                get: { store.params.maxSpeakTokensPerChunk },
                                set: { next in store.updateTuningParams { $0.maxSpeakTokensPerChunk = next } }
                            ), in: 8...64, step: 2)
                            .labelsHidden()
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tech ? "下次会话 · 语言温度 (llm_temperature)" : "下次会话 · 回答随机度")
                            Spacer()
                            Text(InstrumentText.number(store.params.llmTemperature)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { store.params.llmTemperature },
                            set: { next in store.updateTuningParams { $0.llmTemperature = (next * 10).rounded() / 10 } }
                        ), in: 0.0...1.5, step: 0.1)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tech ? "下次会话 · 语音温度 (tts_temperature)" : "下次会话 · 语气变化度")
                            Spacer()
                            Text(InstrumentText.number(store.params.ttsTemperature)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { store.params.ttsTemperature },
                            set: { next in store.updateTuningParams { $0.ttsTemperature = (next * 10).rounded() / 10 } }
                        ), in: 0.0...1.5, step: 0.1)
                    }

                    Toggle(tech ? "下次会话 · 流水线重叠编码 (overlap_encode)" : "下次会话 · 并行预处理", isOn: Binding(
                        get: { store.params.overlapEncode },
                        set: { next in store.updateTuningParams { $0.overlapEncode = next } }
                    ))

                    Divider()

                    Picker(tech ? "需排空重载 · 对话记忆范围 (n_ctx)" : "需排空重载 · 对话记忆范围", selection: Binding(
                        get: { store.params.nCtx },
                        set: { store.updateContextLength($0) }
                    )) {
                        ForEach(contextLengths, id: \.self) { length in
                            Text(tech ? "\(length.formatted()) token" : "\(length.formatted()) 记忆槽位").tag(length)
                        }
                    }

                    HStack(spacing: 8) {
                        MemoryFitBadge(fit: fit)
                        Text(fit.summaryText).font(.caption).foregroundStyle(.secondary)
                    }

                    LabeledContent(tech ? "需排空重载 · GPU 加速层数 (n_gpu_layers)" : "需排空重载 · GPU 加速层数") {
                        HStack(spacing: 8) {
                            Text("\(store.params.nGpuLayers)").monospacedDigit().foregroundStyle(.secondary)
                            Stepper("", value: Binding(
                                get: { store.params.nGpuLayers },
                                set: { next in store.updateTuningParams { $0.nGpuLayers = next } }
                            ), in: 0...99)
                            .labelsHidden()
                        }
                    }

                    if store.pendingReloadRequired {
                        HStack {
                            Text("参数已修改，重新载入模型后生效。")
                                .font(.caption).foregroundStyle(theme.amber)
                            Spacer()
                            Button("立即重载", action: onReloadModel)
                                .disabled(store.isLiveNonEnded || store.isGeneratingTurn)
                        }
                    }

                    Divider()

                    LabeledContent("当前运行时") {
                        Text(store.runtime is SimulationRuntime ? "SimulationRuntime（仿真演示）" : "OmniDuplexAdapter（原生推理）")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Self.auditedCapabilities, id: \.capability) { item in
                        let ready = store.capabilities.allows(item.capability)
                        LabeledContent(item.label) {
                            Text(ready ? "已就绪" : "待接入")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ready ? theme.jade : theme.ink3)
                        }
                    }
                }
                .padding(.top, 8)
            }

            Button("打开诊断与性能 (⌥⌘P)", action: onOpenPerformanceMonitor)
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
        guard profile.availabilityNote == nil else { return false }
        let workload = primaryWorkload(for: profile)
        return store.capabilities.engine.contains(workload) && store.capabilities.platformVerified.contains(workload)
    }

    private func primaryWorkload(for profile: ModelProfile) -> RuntimeCapability {
        switch profile.family {
        case .omniDuplex: .liveVoice
        case .textCode: .turnBasedText
        case .visionDocs, .ocrDocs: .turnBasedVisionDocs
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
