import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI
import UniformTypeIdentifiers

struct VoiceAndPersonaSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let isPerformingVoiceAction: Bool
    let onChooseVoiceFile: () -> Void
    let onResetDefaultVoice: () -> Void
    let onReportError: (String) -> Void

    @State private var newPresetTitle = ""
    @State private var newPresetPrompt = ""
    @State private var showsImportPreset = false

    private static let presetVoices = ["温和自然", "清澈明亮", "沉稳播报"]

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
            return "请先加载支持音色参考的模型（MiniCPM-o）后再选择参考音色或离线音色包。"
        }
        if store.isTemporary && !(store.runtime is SimulationRuntime) {
            return "临时对话禁止写入本地音色缓存，请先关闭临时对话模式。"
        }
        return "参考音色只保存在这台设备上，不同步到云端，在实时会话（或语音模型已加载时）生效。请确认你已获得这段声音本人的使用授权。（任意原始录音端侧即时特征提取克隆 [待引擎特征提取就绪 / 待实测]）"
    }

    var body: some View {
        Form {
            Section {
                Picker("预置参考音色", selection: $prefs.selectedPresetVoice) {
                    ForEach(Self.presetVoices, id: \.self) { voice in
                        Text(voice).tag(voice)
                    }
                }
            } header: {
                Text("预置音色库")
            } footer: {
                Text("单工文字朗读仅在 MiniCPM-o 已驻留内存时复用上述参考音色；其余非语音专才驻留时直接走 macOS 系统离线 AVSpeechSynthesizer。")
            }

            if store.capabilities.allows(.voiceCloning) {
                Section {
                    LabeledContent("当前自定义音色") {
                        Text(store.voiceState?.displayName ?? "未选择（使用预置音色）")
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
                        Button("导入参考音色 WAV / 音色包…", action: onChooseVoiceFile)
                            .foregroundStyle(voiceDisabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                            .tint(voiceDisabled ? .secondary : nil)
                            .disabled(voiceDisabled)
                        Button("恢复默认并擦除", action: onResetDefaultVoice)
                            .foregroundStyle((!store.canModifyLoadedModel || isPerformingVoiceAction) ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                            .tint((!store.canModifyLoadedModel || isPerformingVoiceAction) ? .secondary : nil)
                            .disabled(!store.canModifyLoadedModel || isPerformingVoiceAction)
                    }
                } header: {
                    Text("本地自定义参考音色（永不同步至 iCloud）")
                } footer: {
                    Text(voiceFooterText)
                }
            }

            Section {
                Picker("回答语言偏好", selection: $prefs.replyLanguagePreference) {
                    Text("跟随用户输入").tag("跟随输入")
                    Text("简体中文优先").tag("简体中文")
                    Text("English Preferred").tag("英文优先")
                }

                TextField("怎么称呼你", text: $prefs.userCallName, prompt: Text("留空则不指定"))

                VStack(alignment: .leading, spacing: 8) {
                    Text("当前场景指令")
                        .font(.subheadline)
                    TextEditor(text: $prefs.customSystemPrompt)
                        .font(.body)
                        .frame(minHeight: 70, maxHeight: 105)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8))
                }
                .padding(.vertical, 4)
            } header: {
                Text("称呼、回答语言与当前人设")
            }

            Section {
                ForEach(prefs.personaPresets) { item in
                    let isSelected = prefs.selectedPersonaID == item.id
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.title).fontWeight(isSelected ? .semibold : .regular)
                                if isSelected {
                                    Text("当前选用").font(.caption2).foregroundStyle(theme.jade)
                                }
                            }
                            Text(item.systemPrompt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(isSelected ? "已选用" : "选用") {
                            prefs.applyPersonaByTitle(item.title)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSelected)

                        Button("导出…") { exportPersonaPreset(item) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        if item.id != "companion" {
                            Button("删除", role: .destructive) {
                                prefs.personaPresets.removeAll { $0.id == item.id }
                                if prefs.selectedPersonaID == item.id, let first = prefs.personaPresets.first {
                                    prefs.applyPersonaByTitle(first.title)
                                }
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(theme.cinnabar)
                            .controlSize(.small)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("新建人设名", text: $newPresetTitle)
                    TextField("指令摘要", text: $newPresetPrompt)
                    Button("保存当前为预设") {
                        let title = newPresetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let prompt = newPresetPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty else { return }
                        let created = PersonaPresetItem(
                            id: UUID().uuidString,
                            title: title,
                            callName: "",
                            systemPrompt: prompt.isEmpty ? prefs.customSystemPrompt : prompt,
                            replyLanguage: prefs.replyLanguagePreference,
                            defaultVoice: prefs.selectedPresetVoice,
                            proactiveCooldownSeconds: prefs.proactiveCooldownSeconds,
                            routingPreference: prefs.routingMode
                        )
                        prefs.personaPresets.append(created)
                        prefs.selectedPersonaID = created.id
                        newPresetTitle = ""
                        newPresetPrompt = ""
                    }
                    .buttonStyle(.bordered)
                    .disabled(newPresetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("导入人设文件…") { showsImportPreset = true }
                        .buttonStyle(.bordered)
                }
            } header: {
                Text("轻量场景人设预设与单文件分享")
            } footer: {
                Text("导出的人设文件只包含指令与偏好设置，不含个人对话、已记住的偏好与自定义参考音色。")
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $showsImportPreset, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                var imported = try JSONDecoder().decode(PersonaPresetItem.self, from: data)
                imported.id = UUID().uuidString
                imported.callName = ""
                prefs.personaPresets.append(imported)
                prefs.applyPersonaByTitle(imported.title)
            } catch {
                onReportError("无法读取人设文件：\(error.localizedDescription)")
            }
        }
    }

    private func exportPersonaPreset(_ item: PersonaPresetItem) {
        var sanitized = item
        // Strictly exclude personal call name, conversations, global preferences, and custom voices (I10).
        sanitized.callName = ""
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(item.title)-preset.json"
        panel.title = "导出场景人设预设（不含个人对话与自定义音色）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(sanitized)
            try data.write(to: url, options: .atomic)
        } catch {
            onReportError("导出失败：\(error.localizedDescription)")
        }
    }
}
