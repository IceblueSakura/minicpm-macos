import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct VoiceAndPersonaSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let isPerformingVoiceAction: Bool
    let onChooseVoiceFile: () -> Void
    let onResetDefaultVoice: () -> Void

    private static let personaPresets: [(title: String, prompt: String)] = [
        ("简洁直接", "请用简洁、直接的中文回答，优先给出结论与可执行要点。"),
        ("温和耐心", "请用温和、耐心的口语化方式交流，复杂概念拆成简短句子解释。"),
        ("技术同行", "请像熟悉 macOS 与系统工程的技术同行一样直接讨论，避免空泛客套。")
    ]

    private var voiceDisabled: Bool {
        !store.canModifyLoadedModel ||
            isPerformingVoiceAction ||
            (store.isTemporary && !(store.runtime is SimulationRuntime))
    }

    private var voiceFooterText: String {
        if store.isLiveNonEnded {
            return "实时通话进行中，请先结束通话后再切换参考音色。"
        }
        if !store.isModelLoaded {
            return "请先加载支持音色参考的模型后再选择 WAV 文件。"
        }
        if store.isTemporary && !(store.runtime is SimulationRuntime) {
            return "临时对话禁止写入本地音色缓存，请先关闭临时对话模式。"
        }
        return "所选 WAV 参考音频仅保存在本机应用支持目录中，不会上传到外部服务器。"
    }

    var body: some View {
        Form {
            if store.capabilities.allows(.voiceCloning) {
                Section {
                    LabeledContent("当前音色") {
                        Text(store.voiceState?.displayName ?? "默认参考音色")
                            .foregroundStyle(.secondary)
                    }
                    if store.showsTechInfo, let source = store.voiceState?.promptSource {
                        LabeledContent("音色来源") {
                            Text(source)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 12) {
                        Button("选择参考音色 WAV…", action: onChooseVoiceFile)
                            .foregroundStyle(voiceDisabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                            .tint(voiceDisabled ? .secondary : nil)
                            .disabled(voiceDisabled)
                        Button("恢复默认音色", action: onResetDefaultVoice)
                            .foregroundStyle((!store.canModifyLoadedModel || isPerformingVoiceAction) ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                            .tint((!store.canModifyLoadedModel || isPerformingVoiceAction) ? .secondary : nil)
                            .disabled(!store.canModifyLoadedModel || isPerformingVoiceAction)
                    }
                } header: {
                    Text("参考音色")
                } footer: {
                    Text(voiceFooterText)
                }
            }

            Section {
                TextField("怎么称呼你", text: $prefs.userCallName, prompt: Text("留空则不指定"))

                VStack(alignment: .leading, spacing: 8) {
                    Text("回复风格与人设")
                        .font(.subheadline)
                    TextEditor(text: $prefs.customSystemPrompt)
                        .font(.body)
                        .frame(minHeight: 76, maxHeight: 112)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8))
                        .overlay(alignment: .topLeading) {
                            if prefs.customSystemPrompt.isEmpty {
                                Text("例如：回答简洁直接，复杂问题分点说明…")
                                    .font(.body)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 9)
                                    .allowsHitTesting(false)
                            }
                        }

                    HStack(spacing: 8) {
                        ForEach(Self.personaPresets, id: \.title) { preset in
                            Button(preset.title) {
                                prefs.customSystemPrompt = preset.prompt
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Spacer()
                        if !prefs.customSystemPrompt.isEmpty || !prefs.userCallName.isEmpty {
                            Button("清空") {
                                prefs.userCallName = ""
                                prefs.customSystemPrompt = ""
                            }
                            .minicpmTextAction(theme.ink2)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("称呼与人设")
            } footer: {
                Text("留空时完全沿用模型内置默认提示词；修改后在下次开始实时会话时生效。")
            }
        }
        .formStyle(.grouped)
    }
}
