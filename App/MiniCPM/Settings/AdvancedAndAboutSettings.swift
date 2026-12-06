import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct AdvancedSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var store: DuplexSessionStore
    let onReloadModel: () -> Void
    let onOpenPerformanceMonitor: () -> Void

    private static let auditedCapabilities: [(capability: RuntimeCapability, label: String)] = [
        (.liveVoice, "全双工实时语音"),
        (.visionStillFrame, "实时视觉画面与高清图片"),
        (.screenSharing, "看屏幕"),
        (.duplexTextInject, "通话中插入文字"),
        (.voiceCloning, "参考音色"),
        (.localDirectoryImport, "本地模型目录导入"),
        (.turnBasedText, "纯文本专才多轮对话"),
        (.turnBasedVisionDocs, "单工看图与文档")
    ]

    private var contextLengths: [Int] {
        let standard = [2048, 4096, 8192, 16384, 32768, 65536, 131072]
        return Set(standard.filter { $0 <= store.selectedModel.contextLengthMax } + [store.params.nCtx]).sorted()
    }

    var body: some View {
        let tech = store.showsTechInfo
        let modified = store.params.modifiedCount(comparedTo: store.preset)
        let unitLabel = tech ? "单元" : "秒"
        let fit = store.memoryFit(for: store.selectedModel)

        Form {
            Section("运行预设") {
                Picker("预设档位", selection: Binding(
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
                            .foregroundStyle(theme.amber)
                        Spacer()
                        Button("恢复预设默认") {
                            store.resetTuningToPreset()
                            let target = store.params.listenProbScale
                            Task { await store.updateListenProbScale(target) }
                        }
                        .minicpmTextAction(theme.ink2)
                    }
                }
            }

            Section("实时生效参数") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(tech ? "开口倾向 (listen_prob_scale)" : "开口倾向")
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
                    HStack {
                        Text("更常倾听")
                        Spacer()
                        Text("更积极回应")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            Section("下次会话生效参数") {
                LabeledContent(tech ? "开局先听 (startup_listen_units)" : "开局先听") {
                    HStack(spacing: 8) {
                        Text("\(store.params.startupListenUnits) \(unitLabel)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("", value: Binding(
                            get: { store.params.startupListenUnits },
                            set: { next in store.updateTuningParams { $0.startupListenUnits = next } }
                        ), in: 0...10)
                        .labelsHidden()
                        .accessibilityLabel("开局先听")
                    }
                }

                LabeledContent(tech ? "单段上限 (max_speak_tokens)" : "单次发言长度上限") {
                    HStack(spacing: 8) {
                        Text("\(store.params.maxSpeakTokensPerChunk) token")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("", value: Binding(
                            get: { store.params.maxSpeakTokensPerChunk },
                            set: { next in store.updateTuningParams { $0.maxSpeakTokensPerChunk = next } }
                        ), in: 8...64, step: 2)
                        .labelsHidden()
                        .accessibilityLabel("单次发言长度上限")
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(tech ? "语言温度 (llm_temperature)" : "回答随机度")
                        Spacer()
                        Text(InstrumentText.number(store.params.llmTemperature))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { store.params.llmTemperature },
                        set: { next in store.updateTuningParams { $0.llmTemperature = (next * 10).rounded() / 10 } }
                    ), in: 0.0...1.5, step: 0.1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(tech ? "语音温度 (tts_temperature)" : "语气变化度")
                        Spacer()
                        Text(InstrumentText.number(store.params.ttsTemperature))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { store.params.ttsTemperature },
                        set: { next in store.updateTuningParams { $0.ttsTemperature = (next * 10).rounded() / 10 } }
                    ), in: 0.0...1.5, step: 0.1)
                }

                Toggle(tech ? "流水线重叠编码 (overlap_encode)" : "并行预处理（降低延迟）", isOn: Binding(
                    get: { store.params.overlapEncode },
                    set: { next in store.updateTuningParams { $0.overlapEncode = next } }
                ))
            }

            Section("需重载模型生效参数") {
                Picker(tech ? "对话记忆范围 (n_ctx)" : "对话记忆范围", selection: Binding(
                    get: { store.params.nCtx },
                    set: { store.updateContextLength($0) }
                )) {
                    ForEach(contextLengths, id: \.self) { length in
                        Text(tech ? "\(length.formatted()) token" : "\(length.formatted()) 记忆槽位")
                            .tag(length)
                    }
                }

                HStack(spacing: 8) {
                    MemoryFitBadge(fit: fit)
                    Text(fit.summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LabeledContent(tech ? "GPU 加速层数 (n_gpu_layers)" : "GPU 加速层数") {
                    HStack(spacing: 8) {
                        Text("\(store.params.nGpuLayers)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("", value: Binding(
                            get: { store.params.nGpuLayers },
                            set: { next in store.updateTuningParams { $0.nGpuLayers = next } }
                        ), in: 0...99)
                        .labelsHidden()
                        .accessibilityLabel("GPU 加速层数")
                    }
                }

                if store.pendingReloadRequired {
                    HStack {
                        Text("参数已修改，重新载入模型后生效。")
                            .font(.caption)
                            .foregroundStyle(theme.amber)
                        Spacer()
                        Button("立即重载", action: onReloadModel)
                            .disabled(store.isLiveNonEnded || store.isGeneratingTurn)
                    }
                }
            }

            Section("引擎与能力交集（只读）") {
                LabeledContent("当前运行时") {
                    Text(store.runtime is SimulationRuntime ? "SimulationRuntime（仿真模式）" : "OmniDuplexAdapter（沙盒 Helper）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(Self.auditedCapabilities, id: \.capability) { item in
                    let ready = store.capabilities.allows(item.capability)
                    LabeledContent(item.label) {
                        Text(ready ? "已就绪" : "待接入")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ready ? theme.jade : theme.ink3)
                    }
                }
                Button("打开性能监测窗 (⌥⌘P)", action: onOpenPerformanceMonitor)
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutSettingsPage: View {
    private var versionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    BrandMark()
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("MiniCPM")
                            .font(.title2.weight(.semibold))
                        Text("版本 \(versionString)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("运行在你自己 Mac 上的低打扰端侧多模态个人助手。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("AI 使用告知") {
                Text("你在本应用内正在与本地人工智能模型对话，其生成内容可能包含错误或遗漏，请结合实际情况核对；对于医疗、法律、财务等专业事务，模型回答仅供参考，不能替代专业人士意见。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                linkRow("隐私政策", destination: AppLinks.privacyURL)
                linkRow("使用条款", destination: AppLinks.termsURL)
                linkRow("技术支持", destination: AppLinks.supportURL)
                linkRow("无障碍说明", destination: AppLinks.accessibilityURL)
                LabeledContent("联系邮箱") {
                    Text(AppLinks.contactEmail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("政策与支持")
            } footer: {
                if AppLinks.isPlaceholder {
                    Text("当前为开发期内部占位配置，公开发布前将替换为正式链接与联系地址。")
                }
            }

            Section("开源与字体许可") {
                LabeledContent("端侧模型") {
                    Text("MiniCPM / OpenBMB Model License")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("推理基础库") {
                    Text("llama.cpp (MIT License)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("内置排版字体") {
                    Text("JetBrains Mono · 更纱黑体 · 思源宋体 (SIL OFL 1.1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func linkRow(_ title: String, destination: URL) -> some View {
        HStack {
            Link(title, destination: destination)
            Spacer()
            if AppLinks.isPlaceholder {
                Text("开发期占位")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
