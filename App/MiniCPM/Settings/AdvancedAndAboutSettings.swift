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
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(RuntimeCopy.brandName)
                                .font(.title2.weight(.semibold))
                            Text(RuntimeCopy.brandSubtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text("版本 \(versionString)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("由 OpenBMB 模型驱动的全天候 Mac 桌面伴侣，内容全部在这台设备上处理。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("AI 使用告知") {
                Text("内容由本机 AI 模型生成，可能出错或遗漏；重要医疗、法律和财务决策请核实专业意见。")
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
                    Text("当前链接为测试地址，正式发布前会更新。")
                }
            }

            Section("开源与字体许可") {
                LabeledContent("模型生态") {
                    Text("OpenBMB / MiniCPM Model License")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("底层计算库") {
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

    private func linkRow(_ title: LocalizedStringResource, destination: URL) -> some View {
        Link(destination: destination) {
            Text(title)
        }
    }
}
