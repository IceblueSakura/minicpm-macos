import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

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
                        HStack(spacing: 6) {
                            Text("Sideband")
                                .font(.title2.weight(.semibold))
                            Text("暂定名")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text("版本 \(versionString)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("由 OpenBMB 端侧模型生态驱动的纯本地 Apple 桌面伴侣。")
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
                LabeledContent("端侧模型生态") {
                    Text("OpenBMB / MiniCPM Model License")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("推理基础库") {
                    Text("llama.cpp (MIT License)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("随包代码块字体") {
                    Text("JetBrains Mono (SIL Open Font License 1.1)")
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
