import Foundation

/// Translates engine stage keys, presence states, and low-level fault strings into calm plain copy
/// for **Sidelamp** (`Sidelamp · by OpenBMB`), keeping raw technical tokens gated behind `isDeveloperMode`.
public enum RuntimeCopy {
    public static let brandName = "Sidelamp"
    public static let brandSubtitle = "by OpenBMB"
    public static let brandFullTitle = "Sidelamp · by OpenBMB"

    public static func presenceModeTitle(_ mode: PresenceMode) -> String {
        switch mode {
        case .standby: CoreL10n.string("静默待命")
        case .wake: CoreL10n.string("轻量唤醒")
        case .continuousAmbient: CoreL10n.string("持续倾听")
        }
    }

    public static func presenceModeSubtitle(_ mode: PresenceMode) -> String {
        switch mode {
        case .standby: CoreL10n.string("关闭麦克风，时间提醒保持在线")
        case .wake: CoreL10n.string("低功耗待命，呼唤或按住即可交流")
        case .continuousAmbient: CoreL10n.string("麦克风仅在内存中持续倾听，随口可聊与托付提醒")
        }
    }

    /// One readiness vocabulary for the toolbar dot help, the sidebar footer and the companion HUD.
    public static func readiness(_ state: ModelBundleState, hasInstalledModels: Bool = true) -> String {
        switch state {
        case .loaded: CoreL10n.string("已就绪")
        case .loading: CoreL10n.string("正在准备…")
        case .unloading: CoreL10n.string("正在释放内存…")
        case .quarantined: CoreL10n.string("正在重启…")
        case .failed: CoreL10n.string("模型载入失败")
        case .unloaded: hasInstalledModels ? CoreL10n.string("模型未载入") : CoreL10n.string("尚未安装模型")
        }
    }

    /// One live status vocabulary for the control bar badge, the companion HUD and the empty-call stage.
    public static func turnStatus(_ state: LiveTurnState) -> String {
        switch state {
        case .preparing: CoreL10n.string("正在准备")
        case .listening: CoreL10n.string("聆听中")
        case .userSpeaking: CoreL10n.string("正在接收语音")
        case .thinking: CoreL10n.string("正在想…")
        case .responding: CoreL10n.string("正在回应")
        case .forceListen: CoreL10n.string("等待说完")
        case .overlap: CoreL10n.string("已打断")
        case .paused: CoreL10n.string("已暂停")
        case .restarting: CoreL10n.string("正在重启")
        case .away: CoreL10n.string("离开桌前")
        }
    }

    /// In-call listen mode titles (the 更多 menu and Settings). Deliberately not 持续倾听, which names a presence mode.
    public static func liveListenModeTitle(pushToTalk: Bool) -> String {
        pushToTalk ? CoreL10n.string("按住说话") : CoreL10n.string("一直在听")
    }

    public static func proactivityLevelTitle(_ level: ProactivityLevel) -> String {
        switch level {
        case .quietObserver: CoreL10n.string("克制观察")
        case .proactive: CoreL10n.string("积极搭话")
        }
    }

    public static func reminderTierTitle(_ tier: ReminderTier) -> String {
        switch tier {
        case .shortContextual: CoreL10n.string("短时语境提醒（仅本机）")
        case .durableRecurring: CoreL10n.string("长期 / 周期提醒（同步 Apple 提醒事项）")
        }
    }

    public static func stepDownMessage(_ reason: PresenceStepDownReason) -> String {
        switch reason {
        case .headphoneUnplugged:
            CoreL10n.string("耳机断开了，已暂停。回答不会突然外放，确认后再继续。")
        case .screenLocked:
            CoreL10n.string("屏幕锁定期间已停止采集。回来了，要继续听吗？")
        case .userPaused:
            CoreL10n.string("已手动暂停，点击继续恢复。")
        case .thermalCritical:
            CoreL10n.string("设备温度过高，已暂停全部采集以保护设备，降温后请手动恢复。")
        case .batteryCritical:
            CoreL10n.string("电量低于 5%，已暂停采集以保护设备，接通电源后请手动恢复。")
        case .audioContention(let source):
            if let source, !source.isEmpty {
                CoreL10n.string("检测到 \(source) 正在使用音频，Sidelamp 已自动退让静音，提醒保持在线。")
            } else {
                CoreL10n.string("检测到通话或会议正在使用音频，Sidelamp 已自动退让静音，提醒保持在线。")
            }
        case .onBattery:
            CoreL10n.string("已切换为电池供电，已自动从持续倾听平滑降档以兼顾续航，提醒保持在线。")
        case .thermalFair:
            CoreL10n.string("设备略微发热，已从持续倾听平滑降档至轻量唤醒，提醒保持在线。")
        case .thermalSerious:
            CoreL10n.string("设备明显发热，已从持续倾听平滑降档至静默待命，提醒保持在线。")
        }
    }

    public static func ambientReturnHeadline(from reason: PresenceStepDownReason) -> String {
        switch reason {
        case .onBattery:
            CoreL10n.string("已重新接通电源，要一键回到持续倾听吗？")
        case .thermalFair, .thermalSerious:
            CoreL10n.string("设备温度已恢复正常，要一键回到持续倾听吗？")
        case .audioContention:
            CoreL10n.string("通话或会议已结束，要回到持续倾听吗？")
        default:
            CoreL10n.string("当前工况已就绪，要回到持续倾听吗？")
        }
    }

    public static func loadingStage(_ raw: String, technical: Bool = false) -> String {
        let plain = switch raw {
        case "validating": CoreL10n.string("正在检查模型文件")
        case "llm": CoreL10n.string("正在加载语言能力")
        case "tts": CoreL10n.string("正在准备语音合成")
        case "apm": CoreL10n.string("正在准备听觉模块")
        case "token2wav": CoreL10n.string("正在准备声音输出")
        case "warming_up": CoreL10n.string("正在完成初始化")
        default: CoreL10n.string("正在加载模型")
        }
        guard technical, !raw.isEmpty else { return plain }
        return CoreL10n.string("\(plain)（\(raw)）")
    }

    public static func faultReason(_ raw: String, technical: Bool = false) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CoreL10n.string("运行时遇到问题，请重试。") }
        let lower = trimmed.lowercased()
        let plain: String
        if lower.contains("required file not found") || lower.contains("no such file") || lower.contains("not found") {
            plain = CoreL10n.string("找不到所需的模型文件，请检查目录内容后重新选择。")
        } else if lower.contains("bookmark") {
            plain = CoreL10n.string("模型目录访问权限已失效，请重新选择模型文件夹。")
        } else if lower.contains("initialization failed") || lower.contains("load_bundle") {
            plain = CoreL10n.string("模型启动失败，请确认模型文件完整且内存充足。")
        } else if lower.contains("vision") || lower.contains("image") {
            plain = CoreL10n.string("视觉处理暂时不可用，当前仅保留语音对话。")
        } else if lower.contains("audio") || lower.contains("microphone") {
            plain = CoreL10n.string("音频连接中断，请检查输入与输出设备后重试。")
        } else if lower.contains("timeout") || lower.contains("stalled") || lower.contains("exited") {
            plain = CoreL10n.string("模型服务响应超时并已重启，可以重新载入模型继续使用。")
        } else {
            plain = trimmed
        }
        if technical && plain != trimmed {
            return CoreL10n.string("\(plain)\n（\(trimmed)）")
        }
        return plain
    }
}
