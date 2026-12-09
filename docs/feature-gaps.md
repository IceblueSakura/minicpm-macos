# Sideband 功能缺口台账与下一步补全清单

本文档记录移除 `-sim` 演示路径并完成 UI 最终收口后，当前真实代码库仍存在的**后端引擎、媒体采集、隐私合规、同步与打包缺口**，以及**已保留在代码库中但暂未挂载的 UI 空壳组件清单**，作为下一阶段制定功能补全计划的唯一依据。

- 底层工程硬决策、Spike 1–5 探针与 `omni-duplex` 反馈台账见 [集成路线、实现现状与反馈闭环](integration-and-roadmap.md)。
- 产品规格与安全不变式权威源见 [`minicpm-design` 需求核对总表](../../minicpm-design/docs/product/requirements-checklist.md)。

---

## 1. 多模型推理与自动派发引擎缺口

| 缺口项 | 当前状态 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **非 Omni 回合制 Helper（LES / VLM / OCR）** | `ModelCatalog` 已定义 `MiniCPM5 15B-A2.5B`、`MiniCPM-V 4.7 1B / 35B-A3B`、`MiniCPM-OCR 1.0`，但在真实运行时下均因未接入独立 Helper 而标为「暂不可用」 | `ModelProfiles.swift` (`ModelCatalog`)、`ModelSwitcherView.swift`、`ModelSettingsPage.swift`、`OnboardingAndLockViews.swift` | 基于 `tc-mb/llama.cpp-omni` (`34b4b36`) 实现独立 `sideband-turnbased-helper` 进程与适配器，启用 `LLAMA_MOE_F_NOCACHE=auto`、`park_expert_memory()` 与 `--thinking keep` |
| **MiniCPM-SALA 9B 混合注意力模型** | 标注「后续版本开放」，不可选择/加载 | `ModelCatalog.sala9B` | 上游引擎与打包支持后移除 `availabilityNote` 并接入 `turnBasedText` |
| **模型下载、校验与断点续传** | 模型库仅支持本地已存在模型目录导入，未实现模型在线下载、暂停/继续与完整性校验 | `ModelSettingsPage.swift`、`ModelSwitcherView.swift`、`SavedModelDirectoryStore.swift` | 接入模型仓库清单、校验与托管目录写入流程（受 `I3` 离线模式门禁约束） |
| **单一助理自动派发专才（类 subagent）** | 手动切模已收口至 `ModelReadinessDot` / `⌘K`，但助理由浅到深自动派发专才并汇报步骤尚未接入真实推理流 | `ActionTraceGroupView`（`ReviewCardComponents.swift`）、`LiveConversationTimeline.swift` | 接入宿主调度与 `sideband-turnbased-helper` 后，将真实派发步骤写入对话流 |
| **换用其他模型重新生成与对照切换** | 回答溢出菜单中的「换用其他模型重新生成」当前仅回退到打开 `ModelSwitcherSheet` | `LiveConversationTimeline.swift` | 接入多模型切换与单消息同上下文重答能力，补齐原/备选回答对照切换 |
| **同对话图文铺垫后切实时预填（`F1-4`）** | 文字对话与实时语音切换之间尚未把历史原文/图片无损预填进全双工 KV | `OmniDuplexAdapter.swift`、`DuplexSessionStore.swift` | 补齐 `omni-duplex` `F1-4` 同权重单工 `TurnBasedSession` 及上下文预填 RPC（见 `FB-04`） |

---

## 2. 已保留但暂未挂载的 UI 空壳组件清单

以下组件在去 `-sim` 时保留了完整可编译代码，待对应真实能力落地后按需挂载：

| 组件 / 文件 | 用途 | 挂载前提与接入点 |
|---|---|---|
| `ActionTraceGroupView`（`ReviewCardComponents.swift`） | 无边框折叠步骤流（如「已请 MiniCPM-V 4.7 看图 · 已参考个人偏好」） | 自动派发专才、偏好记忆或跨对话检索接通后，在 `LiveConversationTimeline` 回答上方挂载 |
| `PreferenceInlineStrip`（`ReviewCardComponents.swift`） | 对话内全局个人偏好胶囊条（行内编辑与随时撤销） | 「个人偏好记忆」引擎接通后，接入真实 `AppPreferences.globalPreferences` 读写 |
| `OCRConfidenceCallout`（`ReviewCardComponents.swift`） | 扫描件/票据低把握琥珀标黄表格卡片 | `sideband-turnbased-helper` 采样记录数字 span 最小 softmax 概率后，对 `MiniCPM-OCR 1.0` 结果挂载 |
| `LiveHandoffSuggestionBar`（`ReviewCardComponents.swift`） | 实时通话话轮边界非阻塞专才转交建议条 | 结合话轮检测与 `F1-4` 转交能力，在 `LiveWorkspaceView` `LiveControlsBar` 上方按条件呈现 |
| `PersonalActionProposalCard` / `BatchProposalReviewSheet`（`ReviewCardComponents.swift`） | 个人事务批量预览、逐项勾选微调与可撤回执行卡（相册整理、文件归档、日程/邮件草稿） | 接入相册 / 访达安全书签 / 日历与邮件草稿系统权限及真实执行器后挂载 |
| `WebSearchConfirmationCard`（`ReviewCardComponents.swift`） | 每次联网搜索前明示确认卡（受 `I3` 离线模式拦截） | 接入受控端侧检索与 7 天联网记录后挂载 |
| `AnnotateSheetView`（`AnnotateSheetView.swift`） | 极简圈注弹窗（矩形框选、自由画笔、撤销/清空） | 实现将标注路径合成为真实帧字节（overlay compositing）并随消息/实时帧发送后，在 `TurnComposerView` 与 `LiveControlsBar` 挂载 |
| `AppLockOverlayView`（`OnboardingAndLockViews.swift`） | `I8` 全窗隐私锁遮罩（隐藏底层无障碍树与内容） | 接入 `LocalAuthentication`（Touch ID / Apple Watch / 密码解锁）与空闲锁定计时器后在 `MacMainWindowView` 挂载 |
| `PermissionPrePromptSheet`（`OnboardingAndLockViews.swift`） | 首次请求 TCC 权限前的白话前置说明弹窗 | 保留并在 `PrivacyAndSecuritySettings.swift`「说明」按钮已使用；后续接入真实权限首次触发拦截（看屏/辅助功能/照片/日历）时统一调用 |

---

## 3. 实时媒体与桌面采集缺口

| 缺口项 | 当前状态 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **共听系统音（Process Taps）** | 控制条与状态胶囊已隐藏假入口，尚未采集系统音频并排除自身 PID | `LiveControlsBar.swift`、`Packages/MiniCPMMacMedia` | 按 Spike 2 完成 CoreAudio Process Taps 采集、多轨留存与内存混音后恢复「共听」控制项 |
| **持续看屏取景与隐私窗口自动遮蔽** | 取景预览条与敏感窗遮蔽已隐藏；实时仅支持单次「截取当前屏幕」或「选取图片」 | `LiveControlsBar.swift`、`PrivacyAndSecuritySettings.swift` | 接入 `AVFoundation` / `ScreenCaptureKit` 1 fps 抽帧、`NSWorkspace` 敏感窗口黑名单实时遮蔽与取景条 |
| **实时/图文圈注合成** | `AnnotateSheetView` 画布仅记录内存笔画，未将标注合成到图片字节 | `AnnotateSheetView.swift`、`LiveWorkspaceView.swift` | 实现离屏 `CGContext` 合成带标注帧后恢复控制条与附件卡入口 |
| **本地视频关键帧抽取与时间戳精看** | `+` 仅支持图片与 PDF，未接入视频抽帧与时间戳导航 | `TurnComposerView.swift`、`LiveWorkspaceView.swift` | 接入 `AVAssetImageGenerator` 关键帧抽取、缩略图时间摘要与高清原帧提取 |
| **摄像头实时采集** | 权限页显示「暂未开放」，无摄像头帧采集通道 | `PrivacyAndSecuritySettings.swift`、`Packages/MiniCPMMacMedia` | 接入 `AVCaptureSession` 摄像头帧采集与 `HardwareCaptureTruth.cameraSending` 真相上报 |
| **语音听写输入（文字输入框语音转写）** | 空草稿仅显示禁用的 `↑` 按钮 | `TurnComposerView.swift` | 接入离线 `SpeechAnalyzer` 流式语音听写按钮 |
| **自定义参考音色即时克隆（`FB-06`）** | 仅支持已有 `PromptBundle` / 预置参考音频；任意裸 WAV 无法生成 Token2Wav 声纹特征 | `VoiceAndPersonaSettings.swift`、`MacDesktopActions.swift` | 在 `omni-duplex` 将 CAMPPlus + SpeechTokenizer + Mel 提取子图迁入 C++/GGUF |
| **本地文件导入为模型并写入目录状态（`ModelSwitcherSheet`）** | 仅 `Omni 4.5` 支持外部文件夹导入与记住书签 | `ModelSwitcherView.swift`、`SavedModelDirectoryStore.swift` | 补齐其他模型目录校验与托管导入逻辑 |

---

## 4. 隐私安全、记忆与数据同步缺口

| 缺口项 | 当前状态 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **隐私脱敏窗图片自动识别遮罩** | 支持手动拖拽实心遮罩与 EXIF/GPS 剥离导出；未接入自动文本识别遮罩 | `LocalRedactionView.swift` | 接入 Apple `Vision` (`VNRecognizeTextRequest`) 局部文字框识别 + 正则命中自动生成遮罩框 |
| **应用隐私锁（`I8`）** | 设置页标注「暂未开放」，未启用 `LocalAuthentication` | `PrivacyAndSecuritySettings.swift`、`AppLockOverlayView` | 接入 `LAContext` 生物识别/密码验证、超时锁屏与自动暂停正在进行的推理 |
| **分轨录音保留策略** | 设置页仅作说明，默认同时保留你和 Sideband 双轨；未支持单独开关用户/模型/共听音轨 | `PrivacyAndSecuritySettings.swift`、`DualTrackRecorder` | 在 `MiniCPMMacMedia` 补齐按轨选择写入与清理 |
| **访问与联网审计日志** | 设置页标注「暂未开放」，无 7 天可读本地审计日志 | `PrivacyAndSecuritySettings.swift` | 建立本地结构化访问/联网审计记录存储与查看器（仅记录摘要，受 `I5` 临时旁路约束） |
| **自动清理与系统搜索（Spotlight）** | 设置页标注「暂未开放」 | `DataAndSyncSettings.swift` | 实现按天数自动清理普通对话、及 `CoreSpotlight` 索引（严格排除临时对话） |
| **个人偏好记忆** | 设置页标注「暂未开放」，`AppPreferences.globalPreferences` 无写入来源 | `DataAndSyncSettings.swift`、`PreferenceInlineStrip` | 接入对话偏好提取、本地存储与随时编辑/忘却 |
| **iCloud 加密同步** | 设置页标注「暂未开放」，`AppPreferences.iCloudSyncEnabled` 强制保持 `false`；欢迎引导页已包含双步结构待同步与模型能力补齐后衔接 | `DataAndSyncSettings.swift`、`OnboardingAndLockViews.swift` | 按 Spike 4 实现非沙盒 `embedded.provisionprofile` CloudKit `encryptedValues` 同步与删云（仅同步对话与偏好，不同步模型权重与自定义音色） |
| **对话导入与导出 / 正式法律链接** | 设置页标注「暂未开放」；`AppLinks` 当前仍为占位 URL（`AppLinks.isPlaceholder == true`） | `DataAndSyncSettings.swift`、`AppLinks.swift`、`AboutSettingsPage`、`OnboardingAndLockViews.swift` | 实现标准导出/导入格式，并在正式发布前替换 `AppLinks` 隐私政策、条款、支持与无障碍页面 URL |

---

## 5. 打包、底层性能优化与真机实测缺口

| 缺口项 | 当前状态 | 关联位置 | 目标验证条件 |
|---|---|---|---|
| **非沙盒 DMG Helper Entitlements 拆分（`FB-05`）** | `vendor/omni-duplex/macos/Helper/Helper.entitlements` 含 `app-sandbox` + `inherit` | `docs/integration-and-roadmap.md` | 拆分为非沙盒 Hardened Runtime profile 并通过 Spike 1 公证启动 |
| **离线中文 `SpeechAnalyzer` 真机实测** | 回放卡已接通 `OfflineSpeechTranscriber`，真实权重并发下识别质量与延迟尚未实测 | `MiniCPMMacMedia`、`MacWorkspaceController.swift` | 真机带权重通话后实测转写准确率与延迟 |
| **外放 AEC 播放前沿校准（`FB-01`）** | 已接入 `VoiceProcessingIO` 与 `ackPlayback` | `OmniDuplexAdapter.swift`、`MiniCPMMacMedia` | 外放实机测量播放前沿样本差并校准打断因果裁剪 |
| **5 分钟 KV 滑窗停顿消减（`FB-03` / Spike 3）** | 默认 `4096` 上下文约第 290 单元触发重算停顿 | `vendor/omni-duplex` | 通过 `PruneKv` 滑窗水位/后台重算压低至 `< 1.0 s` |
| **欢迎引导页首次模型导入后状态流转** | `WelcomeOnboardingSheet` Step 2 已按引擎支持能力区分布局，但选中其他模型尚未驱动真实下载/初始化 | `OnboardingAndLockViews.swift` | 随着 `sideband-turnbased-helper` 与下载管线补齐而打通 |
