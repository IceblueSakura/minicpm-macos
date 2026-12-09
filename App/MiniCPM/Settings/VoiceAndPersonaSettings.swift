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
    @State private var showsNewPreset = false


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
            return "临时对话下无法保存自定义音色，请先切换到普通对话。"
        }
        return "自定义音色只留在这台 Mac 上，不同步云端。请确认已获得声音本人授权。"
    }

    var body: some View {
        Form {
            if store.capabilities.allows(.voiceCloning) {
                Section {
                    LabeledContent("当前自定义音色") {
                        Text(store.voiceState?.displayName ?? "未选择（使用默认音色）")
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
                        Button("导入参考音色", action: onChooseVoiceFile)
                            .foregroundStyle(voiceDisabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                            .tint(voiceDisabled ? .secondary : nil)
                            .disabled(voiceDisabled)
                        Button("恢复默认", action: onResetDefaultVoice)
                            .foregroundStyle((!store.canModifyLoadedModel || isPerformingVoiceAction) ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                            .tint((!store.canModifyLoadedModel || isPerformingVoiceAction) ? .secondary : nil)
                            .disabled(!store.canModifyLoadedModel || isPerformingVoiceAction)
                    }
                } header: {
                    Text("自定义参考音色")
                } footer: {
                    Text(voiceFooterText)
                }
            }

            Section {
                Picker("回答语言偏好", selection: $prefs.replyLanguagePreference) {
                    Text("跟随用户输入").tag("跟随输入")
                    Text("简体中文优先").tag("简体中文")
                    Text("英文优先").tag("英文优先")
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
                Text("称呼与当前人设")
            }

            Section {
                // Clicking a row selects it; export/delete live in the row's menu and context menu.
                ForEach(prefs.personaPresets) { item in
                    let isSelected = prefs.selectedPersonaID == item.id
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark")
                            .foregroundStyle(theme.jade)
                            .opacity(isSelected ? 1 : 0)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).fontWeight(isSelected ? .semibold : .regular)
                            Text(item.systemPrompt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Menu {
                            personaActions(item)
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("\(item.title) 的更多操作")
                    }
                    .contentShape(.rect)
                    .onTapGesture { prefs.applyPersonaByTitle(item.title) }
                    .contextMenu { personaActions(item) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
                    .accessibilityAction { prefs.applyPersonaByTitle(item.title) }
                }

                if showsNewPreset {
                    TextField("人设名", text: $newPresetTitle)
                    TextField("指令摘要（留空则使用当前场景指令）", text: $newPresetPrompt)
                }

                HStack(spacing: 8) {
                    if showsNewPreset {
                        Button("取消") {
                            withAnimation(.snappy(duration: 0.2)) { showsNewPreset = false }
                            newPresetTitle = ""
                            newPresetPrompt = ""
                        }
                    }
                    Button(showsNewPreset ? "保存" : "新建人设…") {
                        guard showsNewPreset else {
                            withAnimation(.snappy(duration: 0.2)) { showsNewPreset = true }
                            return
                        }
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
                        withAnimation(.snappy(duration: 0.2)) { showsNewPreset = false }
                    }
                    .disabled(showsNewPreset && newPresetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Spacer()
                    if !showsNewPreset {
                        Button("导入人设…") { showsImportPreset = true }
                    }
                }
            } header: {
                Text("人设预设")
            } footer: {
                Text("导出内容仅含指令与偏好设置，不含对话、全局偏好与自定义音色。")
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

    @ViewBuilder private func personaActions(_ item: PersonaPresetItem) -> some View {
        Button("导出…") { exportPersonaPreset(item) }
        if item.id != "companion" {
            Button("删除", role: .destructive) {
                prefs.personaPresets.removeAll { $0.id == item.id }
                if prefs.selectedPersonaID == item.id, let first = prefs.personaPresets.first {
                    prefs.applyPersonaByTitle(first.title)
                }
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
