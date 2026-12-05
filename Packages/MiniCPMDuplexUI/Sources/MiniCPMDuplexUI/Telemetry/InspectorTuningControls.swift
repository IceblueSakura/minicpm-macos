import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct InspectorTuningControls: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var store: DuplexSessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("预设", selection: Binding(get: { store.preset }, set: applyPreset)) {
                Text("省电").tag(RunPreset.powerSave)
                Text("均衡").tag(RunPreset.balanced)
                Text("细致").tag(RunPreset.detailed)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            boundary("开口倾向", "实时生效")
            Slider(value: Binding(get: { store.params.listenProbScale }, set: updateListen), in: 0.5...2.0, step: 0.1)
                .accessibilityLabel("开口倾向")
                .accessibilityValue(InstrumentText.number(store.params.listenProbScale))

            let unitLabel = store.showsTechInfo ? "单元" : "秒"
            boundary("开局先听", "下次会话生效")
            Stepper(value: $store.params.startupListenUnits, in: 0...10) {
                Text("\(store.params.startupListenUnits) \(unitLabel)").monospacedDigit()
            }
            .accessibilityLabel("开局先听")

            boundary(store.showsTechInfo ? "记忆长度 n_ctx" : "对话记忆范围", "需重载")
            Picker("对话记忆", selection: Binding(get: { store.params.nCtx }, set: store.updateContextLength)) {
                ForEach(contextLengths, id: \.self) { length in
                    Text(store.showsTechInfo ? "\(length.formatted()) token" : "\(length.formatted()) 字").tag(length)
                }
            }
            .labelsHidden()
            let fit = store.memoryFit(for: store.selectedModel)
            MemoryFitBadge(fit: fit)
            Text(fit.summaryText).foregroundStyle(theme.ink2)
            if store.pendingReloadRequired {
                Text("新设置将在重新载入模型后生效。").foregroundStyle(theme.amber)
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
        Task { await store.updateListenProbScale(value) }
    }
}
