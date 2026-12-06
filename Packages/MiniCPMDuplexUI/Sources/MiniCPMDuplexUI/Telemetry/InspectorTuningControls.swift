import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct InspectorTuningControls: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var store: DuplexSessionStore
    var onReloadModel: (() -> Void)? = nil
    @State private var showsMoreParams = false

    var body: some View {
        let modified = store.params.modifiedCount(comparedTo: store.preset)
        let tech = store.showsTechInfo
        VStack(alignment: .leading, spacing: 10) {
            Picker("预设", selection: Binding(get: { store.preset }, set: applyPreset)) {
                Text("省电").tag(RunPreset.powerSave)
                Text("均衡").tag(RunPreset.balanced)
                Text("细致").tag(RunPreset.detailed)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if modified > 0 {
                HStack {
                    Text("自定义 · 已调整 \(modified) 项").foregroundStyle(theme.amber)
                    Spacer()
                    Button("恢复默认") {
                        store.resetTuningToPreset()
                        updateListen(store.params.listenProbScale)
                    }
                    .minicpmTextAction(theme.ink2)
                }
            }

            HStack {
                Text("开口倾向").fontWeight(.medium)
                Spacer()
                Text(tech ? "listen_prob_scale \(InstrumentText.number(store.params.listenProbScale)) · 实时" : "实时生效")
                    .foregroundStyle(theme.ink2).monospacedDigit()
            }
            Slider(
                value: Binding(
                    get: { 2.5 - store.params.listenProbScale },
                    set: { updateListen(2.5 - $0) }
                ),
                in: 0.5...2.0,
                step: 0.1
            )
            .accessibilityLabel("开口倾向")
            .accessibilityValue(InstrumentText.number(store.params.listenProbScale))
            HStack {
                Text("更常倾听")
                Spacer()
                Text("更积极回应")
            }
            .font(.caption2).foregroundStyle(theme.ink3)

            let unitLabel = tech ? "单元" : "秒"
            boundary("开局先听", "下次会话生效")
            Stepper(value: Binding(
                get: { store.params.startupListenUnits },
                set: { next in store.updateTuningParams { $0.startupListenUnits = next } }
            ), in: 0...10) {
                Text("\(store.params.startupListenUnits) \(unitLabel)").monospacedDigit()
            }
            .accessibilityLabel("开局先听")

            boundary(tech ? "记忆长度 n_ctx" : "对话记忆范围", "需重载")
            Picker("对话记忆", selection: Binding(get: { store.params.nCtx }, set: store.updateContextLength)) {
                ForEach(contextLengths, id: \.self) { length in
                    Text(tech ? "\(length.formatted()) token" : "\(length.formatted()) 记忆槽位").tag(length)
                }
            }
            .labelsHidden()
            let fit = store.memoryFit(for: store.selectedModel)
            MemoryFitBadge(fit: fit)
            Text(fit.summaryText).foregroundStyle(theme.ink2)
            if store.pendingReloadRequired {
                HStack(spacing: 8) {
                    Text("新设置将在重新载入模型后生效。").foregroundStyle(theme.amber)
                    Spacer()
                    if let onReloadModel {
                        Button("立即重载", action: onReloadModel)
                            .minicpmTextAction(theme.jade)
                            .disabled(store.isLiveNonEnded || store.isGeneratingTurn)
                    }
                }
            }

            DisclosureGroup("更多参数", isExpanded: $showsMoreParams) {
                VStack(alignment: .leading, spacing: 8) {
                    boundary(tech ? "单段上限 max_speak_tokens" : "单次发言长度上限", "下次会话")
                    Stepper(value: Binding(
                        get: { store.params.maxSpeakTokensPerChunk },
                        set: { next in store.updateTuningParams { $0.maxSpeakTokensPerChunk = next } }
                    ), in: 8...64, step: 2) {
                        Text("\(store.params.maxSpeakTokensPerChunk) token").monospacedDigit()
                    }

                    boundary(tech ? "语言温度 llm_temperature" : "回答随机度", "下次会话")
                    Slider(value: Binding(
                        get: { store.params.llmTemperature },
                        set: { next in store.updateTuningParams { $0.llmTemperature = next } }
                    ), in: 0.0...1.5, step: 0.1)
                    Text(InstrumentText.number(store.params.llmTemperature)).monospacedDigit().foregroundStyle(theme.ink2)

                    boundary(tech ? "语音温度 tts_temperature" : "语气变化度", "下次会话")
                    Slider(value: Binding(
                        get: { store.params.ttsTemperature },
                        set: { next in store.updateTuningParams { $0.ttsTemperature = next } }
                    ), in: 0.0...1.5, step: 0.1)
                    Text(InstrumentText.number(store.params.ttsTemperature)).monospacedDigit().foregroundStyle(theme.ink2)

                    Toggle(tech ? "流水线重叠编码 overlap_encode" : "并行预处理（降低延迟）", isOn: Binding(
                        get: { store.params.overlapEncode },
                        set: { next in store.updateTuningParams { $0.overlapEncode = next } }
                    ))

                    boundary(tech ? "GPU 加速层数 n_gpu_layers" : "GPU 加速层数", "需重载")
                    Stepper(value: Binding(
                        get: { store.params.nGpuLayers },
                        set: { next in store.updateTuningParams { $0.nGpuLayers = next } }
                    ), in: 0...99) {
                        Text("\(store.params.nGpuLayers)").monospacedDigit()
                    }
                }
                .padding(.top, 6)
            }
        }
        .font(.caption)
    }

    private var contextLengths: [Int] {
        let standard = [2048, 4096, 8192, 16384, 32768, 65536, 131072]
        return Set(standard.filter { $0 <= store.selectedModel.contextLengthMax } + [store.params.nCtx]).sorted()
    }

    private func boundary(_ label: String, _ effect: String) -> some View {
        HStack {
            Text(label).fontWeight(.medium)
            Spacer()
            Text(effect).foregroundStyle(theme.ink2)
        }
    }

    private func applyPreset(_ preset: RunPreset) {
        store.applyPreset(preset)
        updateListen(store.params.listenProbScale)
    }

    private func updateListen(_ value: Double) {
        let rounded = (value * 10).rounded() / 10
        Task { await store.updateListenProbScale(rounded) }
    }
}
