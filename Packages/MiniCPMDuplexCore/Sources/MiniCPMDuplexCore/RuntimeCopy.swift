import Foundation

/// Translates engine stage keys and low-level fault strings into calm plain Chinese by default,
/// keeping raw technical tokens available only when requested (`showsTechInfo == true`).
public enum RuntimeCopy {
    public static func loadingStage(_ raw: String, technical: Bool = false) -> String {
        let plain = switch raw {
        case "validating": "正在检查模型文件"
        case "llm": "正在加载语言能力"
        case "tts": "正在准备语音合成"
        case "apm": "正在准备听觉模块"
        case "token2wav": "正在准备声音输出"
        case "warming_up": "正在完成初始化"
        default: "正在加载模型"
        }
        guard technical, !raw.isEmpty else { return plain }
        return "\(plain)（\(raw)）"
    }

    public static func faultReason(_ raw: String, technical: Bool = false) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "运行时遇到问题，请重试。" }
        let lower = trimmed.lowercased()
        let plain: String
        if lower.contains("required file not found") || lower.contains("no such file") || lower.contains("not found") {
            plain = "找不到所需的模型文件，请检查目录内容后重新选择。"
        } else if lower.contains("bookmark") {
            plain = "模型目录访问权限已失效，请重新选择模型文件夹。"
        } else if lower.contains("initialization failed") || lower.contains("load_bundle") {
            plain = "模型启动失败，请确认模型文件完整且内存充足。"
        } else if lower.contains("vision") || lower.contains("image") {
            plain = "视觉处理暂时不可用，当前仅保留语音对话。"
        } else if lower.contains("audio") || lower.contains("microphone") {
            plain = "音频连接中断，请检查输入与输出设备后重试。"
        } else if lower.contains("timeout") || lower.contains("stalled") || lower.contains("exited") {
            plain = "后台推理服务响应超时并已重置，可以重新加载模型继续使用。"
        } else {
            plain = trimmed
        }
        if technical && plain != trimmed {
            return "\(plain)\n（\(trimmed)）"
        }
        return plain
    }
}
