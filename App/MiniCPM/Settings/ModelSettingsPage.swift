import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import SwiftUI

struct ModelSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.modelDownloads) private var downloads
    @State private var switchingID: String?
    @State private var savedDirectorySize: DirectorySize = .estimating
    @State private var showAdvancedParams = false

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
            case .estimating: AppLS("正在估算磁盘体积…")
            case .available(let bytes): InstrumentText.disk(bytes)
            case .unavailable: AppLS("无法估算磁盘体积")
            }
        }
    }

    private static let auditedCapabilities: [(capability: RuntimeCapability, label: String)] = [
        (.liveVoice, AppLS("实时语音通话")),
        (.visionStillFrame, AppLS("实时视觉画面与高清图片")),
        (.screenSharing, AppLS("看屏幕")),
        (.duplexTextInject, AppLS("通话中插入文字")),
        (.voiceCloning, AppLS("参考音色")),
        (.localDirectoryImport, AppLS("导入模型文件夹")),
        (.turnBasedText, AppLS("文字与长文处理")),
        (.turnBasedVisionDocs, AppLS("图片与文档理解"))
    ]

    var body: some View {
        Form {
            currentSlotSection
            catalogSection
            savedDirectorySection
            routingAndPresetSection
            launchSection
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
            if store.isDeveloperMode {
                LabeledContent("能力角色") {
                    Text(store.selectedModel.family.roleTitle)
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("模型状态") {
                Text(bundleStatusText)
                    .foregroundStyle(store.isModelLoaded ? theme.jade : .secondary)
            }
            if store.isModelLoaded, store.isDeveloperMode {
                let profile = store.selectedModel
                LabeledContent("运行内存") {
                    Text(InstrumentText.modelMemoryLabel(for: profile, fit: store.memoryFit(for: profile), in: store))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            let showsLoadedOmniAction = savedModels.savedInfo != nil && !store.residentModelIDs.contains(ModelCatalog.omni45.id)
            if canImportDirectories || showsLoadedOmniAction || store.isModelLoaded || store.pendingReloadRequired {
            HStack(spacing: 10) {
                if canImportDirectories {
                    Button(savedModels.savedInfo == nil ? AppLS("导入本地模型…") : AppLS("导入其他模型…"), action: onChooseModelDirectory)
                        .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                }
                if showsLoadedOmniAction {
                    Button("载入上次 Omni", action: onLoadSavedModel)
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
            }
        } header: {
            Text("当前模型")
        } footer: {
            if store.isLiveNonEnded {
                Text("实时通话中无法切换或释放模型，结束后可再操作。")
            } else if canImportDirectories {
                Text("导入模型不会改动原文件。")
            }
        }
    }

    private static let idleAutoUnloadOptions: [(label: String, minutes: Int)] = [
        (AppLS("15 分钟"), 15),
        (AppLS("30 分钟（默认）"), 30),
        (AppLS("60 分钟"), 60),
        (AppLS("从不自动释放"), 0)
    ]

    private var launchSection: some View {
        Section {
            Toggle("启动时自动载入上次模型", isOn: $prefs.autoLoadLastModelOnLaunch)

            Picker("空闲自动释放统一内存", selection: Binding(
                get: { prefs.idleAutoUnloadMinutes },
                set: { next in
                    prefs.idleAutoUnloadMinutes = next
                    store.idleAutoUnloadPolicy = next > 0
                        ? IdleAutoUnloadPolicy(enabled: true, minutes: next)
                        : .never
                }
            )) {
                ForEach(Self.idleAutoUnloadOptions, id: \.minutes) { option in
                    Text(option.label).tag(option.minutes)
                }
            }
        } header: {
            Text("启动与内存回收")
        } footer: {
            Text("空闲超时后自动释放统一内存；插电处于「持续倾听」常驻态时不会强制卸载模型，离电或切回待命后按此规则生效。")
        }
    }

    private var savedDirectorySection: some View {
        let rememberedSpecialists = store.availableModels.compactMap { profile -> (ModelProfile, SavedSpecialistModelInfo)? in
            guard let info = savedModels.savedSpecialists[profile.id] else { return nil }
            return (profile, info)
        }
        let hasAssociations = savedModels.savedInfo != nil || !rememberedSpecialists.isEmpty
        return Section {
            if let info = savedModels.savedInfo {
                LabeledContent("Omni 4.5 已记住目录") {
                    Text(info.folderName).foregroundStyle(.secondary)
                }
                LabeledContent("外部目录占用") {
                    Text(savedDirectorySize.label).monospacedDigit().foregroundStyle(.secondary)
                }
                if store.isDeveloperMode {
                    LabeledContent("模型文件") {
                        Text(info.modelFilename)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    if canImportDirectories {
                        Button("导入或更换…", action: onChooseModelDirectory)
                            .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                    }
                    Button("取消关联", role: .destructive) {
                        savedModels.clear()
                    }
                    .foregroundStyle(theme.cinnabar)
                    .tint(theme.cinnabar)
                }
            }
            ForEach(rememberedSpecialists, id: \.0.id) { profile, info in
                LabeledContent(profile.displayName) {
                    HStack(spacing: 8) {
                        Text(info.folderName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("取消关联", role: .destructive) {
                            savedModels.clearSpecialist(profileID: profile.id)
                            (store.runtime as? any ModelImportRuntime)?.unregisterSpecialistWeights(forProfileID: profile.id)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(theme.cinnabar)
                    }
                }
            }
            if canImportDirectories && !hasAssociations {
                Text("尚未导入外部模型目录或 GGUF 文件。支持导入 MiniCPM-o 4.5 目录及 MiniCPM5 / MiniCPM-V 4.7 / MiniCPM-OCR 1.0 专才目录或 .gguf 文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            if canImportDirectories || hasAssociations { Text("已记住的本地模型目录") }
        }
        .task(id: savedModels.associationRevision) { await estimateSavedDirectorySize() }
    }

    /// Local directory import is a developer-mode feature (`desktop-surfaces.md`); downloads are the main path.
    private var canImportDirectories: Bool {
        store.isDeveloperMode && store.capabilities.allows(.localDirectoryImport)
    }

    /// Weights are on this Mac: a managed download, a remembered import, or already resident.
    private func hasFiles(_ profile: ModelProfile) -> Bool {
        _ = downloads?.installRevision
        if store.residentModelIDs.contains(profile.id) { return true }
        if downloads?.hasInMemoryInstalledModel(profile.id) == true { return true }
        if MacDesktopActions.managedModelDirectory(for: profile) != nil { return true }
        if profile.id == ModelCatalog.omni45.id { return savedModels.savedInfo != nil }
        return savedModels.savedSpecialists[profile.id] != nil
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
        if store.pendingReloadRequired { return AppLS("需重载") }
        switch store.bundleState {
        case .loading(let stage, _): return RuntimeCopy.loadingStage(stage, technical: store.isDeveloperMode)
        case .quarantined(_, let waiting): return waiting ? AppLS("正在重置服务") : AppLS("服务已重置")
        case .unloaded, .loaded, .unloading, .failed: return RuntimeCopy.readiness(store.bundleState)
        }
    }

    private var catalogSection: some View {
        Section {
            ForEach(supportedModels) { profile in
                catalogRow(profile, available: true)
            }
            ForEach(unavailableModels) { profile in
                catalogRow(profile, available: false)
            }
        } header: {
            Text("模型库")
        } footer: {
            Text("下载的模型保存在本机，不会进入 Time Machine 备份；已根据这台 Mac 的内存自动评估可运行性。")
        }
    }

    @ViewBuilder
    private func catalogRow(_ profile: ModelProfile, available: Bool) -> some View {
        let fit = store.memoryFit(for: profile)
        let selected = store.selectedModel.id == profile.id
        let resident = store.residentModelIDs.contains(profile.id)
        let installed = hasFiles(profile)

        HStack(alignment: .top, spacing: 10) {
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
                        Text("暂不可用")
                            .font(.caption2)
                            .foregroundStyle(theme.ink2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.sunken, in: .capsule)
                    } else if resident {
                        Text("运行中")
                            .font(.caption2)
                            .foregroundStyle(theme.jade)
                    }
                }
                Text(profile.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if store.isDeveloperMode {
                    Text("\(profile.family.roleTitle) · \(profile.parameterLabel) · \(profile.quantizationLabel)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                if available && !installed {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        ModelDownloadControl(profile: profile)
                        if canImportDirectories {
                            Button("从本地目录导入…", action: onChooseModelDirectory)
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(store.isLiveNonEnded || store.isGeneratingTurn || !store.canReloadOrStartModel)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                if store.isDeveloperMode {
                    Text(InstrumentText.modelMemoryLabel(for: profile, fit: fit, in: store))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(available ? .primary : .secondary)
                }
                if fit.level != .fits {
                    MemoryFitBadge(fit: fit)
                }
            }

            Group {
                if available && installed {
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
            .frame(minWidth: 56, alignment: .trailing)
        }
        .opacity(available ? 1 : 0.68)
    }

    private var routingAndPresetSection: some View {
        let modified = store.params.modifiedCount(comparedTo: store.preset)
        return Section {
            Toggle("文字回答默认开启深度思考", isOn: $prefs.defaultDeepThinking)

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
            Text("运行")
        } footer: {
            Text(presetFooterText)
        }
    }

    private var collapsedAdvancedSection: some View {
        let tech = store.isDeveloperMode
        let fit = store.memoryFit(for: store.selectedModel)

        return Section {
            DisclosureGroup("高级参数", isExpanded: $showAdvancedParams) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tech ? AppLS("实时生效 · 开口倾向 (listen_prob_scale)") : AppLS("实时生效 · 开口倾向"))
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

                    LabeledContent(tech ? AppLS("下次会话 · 单段上限 (max_speak_tokens)") : AppLS("下次会话 · 单次发言长度")) {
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
                            Text(tech ? AppLS("下次会话 · 语言温度 (llm_temperature)") : AppLS("下次会话 · 回答随机度"))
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
                            Text(tech ? AppLS("下次会话 · 语音温度 (tts_temperature)") : AppLS("下次会话 · 语气变化度"))
                            Spacer()
                            Text(InstrumentText.number(store.params.ttsTemperature)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { store.params.ttsTemperature },
                            set: { next in store.updateTuningParams { $0.ttsTemperature = (next * 10).rounded() / 10 } }
                        ), in: 0.0...1.5, step: 0.1)
                    }

                    Toggle(tech ? AppLS("下次会话 · 流水线重叠编码 (overlap_encode)") : AppLS("下次会话 · 并行预处理"), isOn: Binding(
                        get: { store.params.overlapEncode },
                        set: { next in store.updateTuningParams { $0.overlapEncode = next } }
                    ))

                    Divider()

                    Picker(tech ? AppLS("需重新载入 · 对话记忆长度 (n_ctx)") : AppLS("需重新载入 · 对话记忆长度"), selection: Binding(
                        get: { store.params.nCtx },
                        set: { store.updateContextLength($0) }
                    )) {
                        ForEach(contextLengths, id: \.self) { length in
                            Text(tech ? "\(length.formatted()) token" : AppLS("\(length.formatted()) 字容量")).tag(length)
                        }
                    }

                    HStack(spacing: 8) {
                        MemoryFitBadge(fit: fit)
                        Text(fit.summaryText).font(.caption).foregroundStyle(.secondary)
                    }

                    LabeledContent(tech ? AppLS("需重新载入 · GPU 加速层数 (n_gpu_layers)") : AppLS("需重新载入 · GPU 加速层数")) {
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

                    if tech {
                        Divider()

                        ForEach(Self.auditedCapabilities, id: \.capability) { item in
                            let ready = store.capabilities.allows(item.capability)
                            LabeledContent(item.label) {
                                Text(ready ? AppLS("已就绪") : AppLS("暂未开放"))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ready ? theme.jade : theme.ink3)
                            }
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
        case .powerSave: AppLS("省电模式：更短的对话记忆窗口与更克制的开口倾向。")
        case .balanced: AppLS("均衡模式：面向大多数日常任务的推荐默认配置。")
        case .detailed: AppLS("细致模式：更长上下文记忆与更完整的表达。")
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
        switchingID = profile.id
        Task {
            defer { switchingID = nil }
            if MacDesktopActions.managedModelDirectory(for: profile) != nil {
                if let message = await MacDesktopActions.loadManagedModel(profile, store: store) {
                    onReportError(message)
                }
                return
            }
            do {
                try await store.switchModel(to: profile)
            } catch {
                onReportError(error.localizedDescription)
            }
        }
    }
}
