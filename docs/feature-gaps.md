# Sidelamp 功能缺口台账与下一步补全清单

本文档诚实记录 `main` 当前代码库与 **Sidelamp** 定版规格（全天候桌前陪伴 + 三档监听与时间感知 + 32 GiB+ 下常驻 Omni 派发 LES 专才）之间的**已落地里程碑**与**剩余真实缺口**（按 `v0.5` 收口 / `v1.0` 旗舰 / 次级技能池分层），以及已实现可编译但暂未挂载的 UI 组件清单。

- 两阶段发布战略、32 GiB+ 实测数据、需求反哺技术矩阵、Spike 1–5 进展与 `omni-duplex` 反馈台账见 [集成路线、实现现状与反馈闭环](integration-and-roadmap.md)。
- 产品规格与安全不变式权威源见 [`minicpm-design` 需求核对总表](../../minicpm-design/docs/product/requirements-checklist.md)。

---

## 0. 已在 `main` 落地的 `v0.5` 主线能力（归档核对）

> 以下原主线缺口已完成实现与单模块/集成验证，不再重复列为缺口：

- **Sidelamp 品牌资产与视觉微调**：`Sidelamp · by OpenBMB` 全仓用户文案迁移、方案 A 弧罩微光 `BrandMark` 与 Liquid Glass `AppIcon.icon`、`SidelampMenuBarIcon` 三档图标、`.round` 圆润双轨波形与 `ThemeSwatchGrid` 护眼暖纸提示。
- **侧栏置顶「今日（伴随流）」**：独立常驻容器（`I9` 不可删除，支持清空与按期清理）、上午/中午/下午/晚间时段柔和分隔、HUD 截屏自动交付至伴随流（`I5` 临时会话严格隔离）。
- **默认可见轻盈单行折叠专才派发行**：`ActionTraceGroupView` 与 `isDeveloperMode`（开发者模式） 解耦（`I12`），在 `LiveConversationTimeline` 回答上方默认渲染并接入 `TurnBasedSpecialistAdapter` 实时派发状态与 OCR 低把握数值提示。
- **持续倾听纯内存边界 + 24h 纯文本回顾 + 主动通话三轨开关**：`MiniCPMMacMedia` `.ambientRAMOnly` 零落盘与 30s RAM 环形缓冲、可开关的 `Ambient24hRecallStore`（默认关闭、满 24h 焚毁、关闭即清、`I5` 隔离）、以及专注通话三轨留存开关（`AudioTrackRetentionPolicy`）。
- **宿主侧混合双轨时间提醒与 Apple Reminders 基础同步**：`ReminderStore` + `EventKitReminderSync`（长期/周期写入 Apple Reminders，短时语境留本机）+ `UNUserNotificationCenter` 锁屏脱敏通知（`I8`）+ 菜单栏/伴随流/设置页内联提醒卡与离座汇总（`AwayReturnSummary`）。
- **菜单栏三档在场 + 按需浮现 Liquid Glass HUD + 会议退让与供电/温控降档**：`MacMenuBarView`、`MacCompanionPanelController`、`CompanionHUDView`、`MacWorkspaceController`、`MacSystemLifecycleMonitor` 与 `AudioContentionMonitor` 全链打通（菜单栏、设置页、HUD 三端共用同一套在场切换与竞争恢复逻辑）。
- **独立 `sidelamp-turnbased-helper` 与 `DualEngineRuntimeRouter` 双引擎路由**：基于 `tc-mb/llama.cpp-omni`（`7bee433`）静态构建并完成 Apple M5 32 GiB 三专才实测（`MiniCPM5 15B` 35.7 tok/s & 1,320 MiB Metal park、`MiniCPM-OCR 1.0` 87.0 tok/s & 数字低把握检测、`MiniCPM-V 4.7 35B` 19.3 tok/s & 3.34 GiB peak / 1,980 MiB Metal park）；已在 `MiniCPMApp` 启用双引擎路由，开放 `MiniCPM5` / `MiniCPM-V 4.7` / `MiniCPM-OCR 1.0` 本地目录与 `.gguf` 文件导入并分模型记忆书签（`MiniCPM-SALA 9B` 维持 `后续版本开放`）。

---

## 1. `v0.5` 收口缺口（社区预览版发布前仍需补齐）

| 缺口项 | 当前状态 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **托管模型下载来源与正式清单** | 下载器已落地：`ModelDownloadCenter`（Core 状态机：离线阻断 `I3`、联网记录 `I7`、未下完文件保留与清理、两次校验失败才删除、滑动窗口速度与剩余时间）+ `URLSessionModelDownloadTransport`（HEAD 探测校验文件长度、`Range` 断点续传、断流换源续传、SHA-256 校验、托管目录与 `.partial` 排除出 Time Machine）；设置、`⌘K` 面板、空状态与欢迎页均以下载为主。内置清单尚无下载来源，界面显示「下载暂未开放」；DEBUG 可用 `-model-catalog <json>` 指向本地模拟清单 | `ModelDownloads.swift`、`ModelDownloadTransport.swift`、`ModelDownloadViews.swift` | 确定正式下载来源与各模型发布文件清单（路径、字节数、SHA-256），真实来源下载与校验 **[待实测]** |
| **高阶自动派发路由启发式与实时转交** | `DualEngineRuntimeRouter` 当前按附件/关键词自动派发专才（纯文本优先已驻留或 `MiniCPM5`，带图/文档优先 `V 4.7` / `OCR`），尚未接入复杂多步路由启发式与实时通话话轮边界非阻塞转交 | `DualEngineRuntimeRouter.swift`、`LiveHandoffSuggestionBar`（`ReviewCardComponents.swift`） | 补齐意图复杂度路由与实时话轮边界专才转交建议条挂载 |
| **OCR 低把握数值表格专卡 & 换模型重答对照** | OCR 低把握数值已通过 `TurnBasedSpecialistAdapter` 写入派发详情与 `ActionTraceItem`；但专用琥珀标黄表格卡片 `OCRConfidenceCallout` 尚未挂载，回答溢出菜单「换用其他模型重新生成」仍回退打开 `ModelSwitcherSheet` | `LiveConversationTimeline.swift`、`ReviewCardComponents.swift` | 将结构化 OCR 表格/span 元数据绑定至 `OCRConfidenceCallout`，并补齐单消息同上下文重答与原/备选对照切换 |
| **实时/图文圈注离屏合成** | `AnnotateSheetView` 画布仅记录内存笔画，未将标注路径合成到实际帧字节 | `AnnotateSheetView.swift`、`LiveWorkspaceView.swift` | 实现离屏 `CGContext` 合成带标注 JPEG 后在 `TurnComposerView` 与 `LiveControlsBar` 挂载入口 |
| **双 Helper 同跑全权重真机压测与音频校准** | `sidelamp-turnbased-helper` 3 模型已在 M5 32 GiB 单测通过，但与 `omni-duplex-helper` 载入真实 `MiniCPM-o 4.5` 全模态权重同时运行的长期 UMA 压测、外放 AEC 播放前沿校准（`FB-01`）与中文离线 `SpeechAnalyzer` 均 **[待实测]** | `docs/integration-and-roadmap.md`、`MiniCPMMacMedia`、`OmniDuplexAdapter.swift` | 真机挂载完整 Omni 4.5 + LES 专才权重完成 Spike 1 联合压测、`FB-01` 校准与中文离线转写验收 |
| **正式发布法律链接与欢迎页模型初始化流转** | `AppLinks` 当前仍为占位 URL（`AppLinks.isPlaceholder == true`）；`WelcomeOnboardingSheet` 第 2 步已改为就地下载 / 「直接使用」/「先不下载」，不卡在下载步骤 | `AppLinks.swift`、`OnboardingAndLockViews.swift`、`AdvancedAndAboutSettings.swift` | 正式发布前替换隐私政策/条款/支持 URL |

---

## 2. `v1.0` 全天候时间感知旗舰缺口

| 缺口项 | 当前状态 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **极低功耗本地「轻量唤醒」声学门控管线** | 三档在场态（含 `.wake`）状态机、菜单栏/HUD/设置切换与退让规则已完整落地，但尚未接入低功耗本地唤醒词/声学门控模型（ANE/CPU） | `PresenceModels.swift`、`MiniCPMMacMedia`、`MacWorkspaceController.swift` | 按 Spike 3 立项并接入超低功耗本地唤醒门控层，实现「轻量唤醒」到 Omni 的毫秒级热切衔接 |
| **下一代 Time-Aware Omni 四项高阶时间感知与引擎协议** | 宿主侧已具备提醒调度、礼貌延后与离座时长汇总结构，但尚未对接下一代时间感知 Omni 模型的自然语言延后/销项、隐式承诺提取与时间锚点回溯协议 | `ReminderEngine.swift`、`DuplexSessionStore.swift`、`vendor/omni-duplex` | 随下一代 Time-Aware Omni 模型与 `omni-duplex` 时间注入/礼貌时机协议落地 |
| **Apple Reminders 完整双向同步（冲突与外部变更拉取）** | `EventKitReminderSync` 已落地 App → Apple Reminders 的长期/周期写入、完成与删除同步，但尚未反向监听 `EKEventStoreChangedNotification` 拉取 iPhone/Watch 端完成的提醒状态 | `EventKitReminderSync.swift`、`ReminderEngine.swift` | 接入 `EKEventStoreChanged` 增量拉取与冲突合并策略，闭环离座双向同步 |
| **5 分钟 KV 滑窗停顿消减（`FB-03`）与同对话图文预填（`FB-04`）** | `omni-duplex` 默认 `4096` 上下文约第 290 单元触发 `~6.567 s` 因果重算停顿；图文转实时通话尚无无损 KV 预填 RPC | `vendor/omni-duplex`、`OmniDuplexAdapter.swift` | 在上游 `omni-duplex` 推进 `P1-4`（`PruneKv` `< 1.0 s`）与 `F1-4` 同权重单工预填 RPC |
| **并发状态机 TLA+ 闭环核验（Spike 5）** | 已由 Swift Testing 覆盖核心不变量，尚未建立 TLC 形式化模型核验全部并发交错 | `docs/integration-and-roadmap.md` | 对 `presenceMode × L1/L2/L3 × reminders`、`rollingReplay × LiveSession`、`L4 × I4`、`I9 × I5` 建 TLC 模型并验证 |
| **上游 `omni-duplex` CMake 非沙盒 Helper 打包拆分（`FB-05`）** | 宿主侧已通过 `App/MiniCPMHelper.entitlements` 与 `build-signed-app.sh` 重签旁路并通过验证，上游 `vendor/omni-duplex/macos/Helper/Helper.entitlements` 仍含 `app-sandbox` + `inherit` | `vendor/omni-duplex`、`scripts/build-signed-app.sh` | 向上游 `omni-duplex` 提交非沙盒 Hardened Runtime CMake profile 拆分 |

---

## 3. 已实现但暂未挂载的 UI 组件清单

以下组件已在代码库中保持可编译状态，待对应后端或采集能力接通后按需挂载（`ActionTraceGroupView` 与 `InlineReminderCardView` 已正式挂载至主对话流）：

| 组件 / 文件 | 用途 | 挂载前提与接入点 |
|---|---|---|
| `PreferenceInlineStrip`（`ReviewCardComponents.swift`） | 对话内全局个人偏好胶囊条（行内编辑与随时撤销） | 「个人偏好记忆」引擎接通后，接入真实 `AppPreferences.globalPreferences` 读写 |
| `OCRConfidenceCallout`（`ReviewCardComponents.swift`） | 扫描件/票据低把握琥珀标黄表格卡片 | `TurnBasedSpecialistAdapter` 输出结构化表格/数值 span 后，对 `MiniCPM-OCR 1.0` 结果挂载 |
| `LiveHandoffSuggestionBar`（`ReviewCardComponents.swift`） | 实时通话话轮边界非阻塞专才转交建议条 | 结合话轮检测与 `F1-4` 转交能力，在 `LiveWorkspaceView` `LiveControlsBar` 上方按条件呈现 |
| `PersonalActionProposalCard` / `BatchProposalReviewSheet`（`ReviewCardComponents.swift`） | 个人事务批量预览、逐项勾选微调与可撤回执行卡（相册整理、文件归档、日程/邮件草稿） | 接入相册 / 访达安全书签 / 日历与邮件草稿系统权限及真实执行器后挂载 |
| `WebSearchConfirmationCard`（`ReviewCardComponents.swift`） | 每次联网搜索前明示确认卡（受 `I3` 离线模式拦截） | 接入受控端侧检索与 7 天联网记录后挂载 |
| `AnnotateSheetView`（`AnnotateSheetView.swift`） | 极简圈注弹窗（矩形框选、自由画笔、撤销/清空） | 实现将标注路径合成为真实帧字节（overlay compositing）并随消息/实时帧发送后，在 `TurnComposerView` 与 `LiveControlsBar` 挂载 |
| `AppLockOverlayView`（`OnboardingAndLockViews.swift`） | `I8` 全窗隐私锁遮罩（隐藏底层无障碍树与内容） | 接入 `LocalAuthentication`（Touch ID / Apple Watch / 密码解锁）与空闲锁定计时器后在 `MacMainWindowView` 挂载 |
| `PermissionPrePromptSheet`（`OnboardingAndLockViews.swift`） | 首次请求 TCC 权限前的白话前置说明弹窗 | 已在 `PrivacyAndSecuritySettings.swift`「说明」按钮使用；后续接入真实权限首次触发拦截（看屏/辅助功能/照片/日历）时统一调用 |

---

## 4. 次级工具与延伸技能池缺口（不阻塞 `v0.5` / `v1.0` 主线）

| 缺口项 | 当前状态 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **MiniCPM-SALA 9B 混合注意力模型** | 诚实标注「后续版本开放」，不可选择/加载 | `ModelCatalog.sala9B` | 上游引擎与打包支持后移除 `availabilityNote` 并接入 `turnBasedText` |
| **共听系统音（Process Taps）** | 控制条与状态胶囊隐藏假入口，专注通话三轨留存开关与存储结构已就位，尚未采集系统音频并排除自身 PID | `LiveControlsBar.swift`、`Packages/MiniCPMMacMedia` | 按 Spike 2 完成 CoreAudio Process Taps 采集、多轨留存与内存混音后恢复「共听」控制项 |
| **持续看屏取景与隐私窗口自动遮蔽** | 实时支持单次「截取当前屏幕」或「选取图片」；1 fps 持续看屏与敏感窗黑名单自动遮蔽尚未接入 | `LiveControlsBar.swift`、`PrivacyAndSecuritySettings.swift` | 接入 `ScreenCaptureKit` 1 fps 抽帧、`NSWorkspace` 敏感窗口黑名单实时遮蔽与取景条 |
| **本地视频关键帧抽取与时间戳精看** | `+` 支持图片与 PDF，未接入视频抽帧与时间戳导航 | `TurnComposerView.swift`、`LiveWorkspaceView.swift` | 接入 `AVAssetImageGenerator` 关键帧抽取、缩略图时间摘要与高清原帧提取 |
| **摄像头实时采集** | 权限页显示「暂未开放」，无摄像头帧采集通道 | `PrivacyAndSecuritySettings.swift`、`Packages/MiniCPMMacMedia` | 接入 `AVCaptureSession` 摄像头帧采集与 `HardwareCaptureTruth.cameraSending` 真相上报 |
| **语音听写输入（文字输入框语音转写）** | 空草稿显示禁用的 `↑` 按钮 | `TurnComposerView.swift` | 接入离线 `SpeechAnalyzer` 流式语音听写按钮 |
| **自定义参考音色即时克隆（`FB-06`）** | 仅支持已有 `PromptBundle` / 预置参考音频；任意裸 WAV 无法生成 Token2Wav 声纹特征 | `VoiceAndPersonaSettings.swift`、`MacDesktopActions.swift` | 在 `omni-duplex` 将 CAMPPlus + SpeechTokenizer + Mel 提取子图迁入 C++/GGUF |
| **隐私脱敏窗图片自动识别遮罩** | 支持手动拖拽实心遮罩、文本正则脱敏与 EXIF/GPS 剥离导出；未接入自动文本识别遮罩 | `LocalRedactionView.swift` | 接入 Apple `Vision` (`VNRecognizeTextRequest`) 局部文字框识别 + 正则命中自动生成遮罩框 |
| **应用隐私锁（`I8` 生物识别验证）** | `DuplexSessionStore.setAppLocked`、菜单栏/设置页提醒隐藏与 HUD 隐藏已就位；但设置页解锁认证仍标注「暂未开放」，未启用 `LocalAuthentication` | `PrivacyAndSecuritySettings.swift`、`AppLockOverlayView` | 接入 `LAContext` 生物识别/密码验证与超时自动锁定 |
| **访问审计日志** | 联网记录已落地（「隐私与安全 › 审计 › 联网记录」，按下载任务记录目的、主机、文件与字节，`NetworkActivityLog` 持久化到 `network-log.json`）；访问记录仍标注「暂未开放」，无 7 天可读本地访问日志 | `PrivacyAndSecuritySettings.swift`、`ModelDownloads.swift` | 建立本地结构化访问审计记录存储与查看器（仅记录摘要，受 `I5` 临时旁路约束） |
| **自动清理与系统搜索（Spotlight）** | 设置页标注「暂未开放」 | `DataAndSyncSettings.swift` | 实现按天数自动清理普通对话及 `CoreSpotlight` 索引（严格排除临时对话） |
| **个人偏好记忆** | 设置页标注「暂未开放」，`AppPreferences.globalPreferences` 无自动写入来源 | `DataAndSyncSettings.swift`、`PreferenceInlineStrip` | 接入对话偏好提取、本地存储与随时编辑/忘却 |
| **iCloud 加密同步** | 设置页标注「暂未开放」，`AppPreferences.iCloudSyncEnabled` 强制保持 `false` | `DataAndSyncSettings.swift`、`MiniCPMApp.swift` | 按 Spike 4 实现非沙盒 `embedded.provisionprofile` CloudKit `encryptedValues` 同步与删云 |
| **对话导入与导出** | 设置页标注「暂未开放」 | `DataAndSyncSettings.swift` | 实现标准对话导出/导入格式 |

---

## 5. 本轮 UI/UX 迭代遗留（2026-12-12 阶段审阅）

> 本轮按 7 阶段计划推进：阶段 0–4 已落地（`5045745`、`0aa0cd0`、`62d1cdb`、`89821a6`；规格侧 `722bc9a`、`d1ac433`、`82f3753`）。以下为实施与实机走查中发现、尚未处理的问题，以及剩余阶段。

| 遗留项 | 现象 / 原因 | 相关文件 / 符号 | 计划 |
|---|---|---|---|
| **侧栏底部状态与空状态措辞不一致** | 未安装任何模型时，主窗空状态写「尚未安装模型」，侧栏底部仍写「模型未载入」；规格要求两处一致（`desktop-surfaces.md`） | `ConversationSidebarView.plainReadiness`、`InstrumentText` | 阶段 6 文案整理时按「是否已有本机模型」区分 |
| **续传跨重启不并入同一条联网记录** | `I7` 要求暂停后续传追加到同一下载任务；当前任务 ID 只在本次运行内保留，退出应用后再「继续下载」会新建一条记录 | `ModelDownloadCenter.logTaskIDs`、`NetworkActivityLog` | 将任务 ID 与未下完文件一同持久化（如写入 `.partial/<id>/` 旁的元数据） |
| **全局快捷键无法发现跨应用冲突** | Carbon `RegisterEventHotKey` 对其他进程已注册的同一组合仍返回成功（实测两个实例同时注册 `⇧⌘L` 均成功），「已被其他应用占用」提示只在本进程注册失败时出现 | `GlobalHotKeyCenter.register` | 评估录制时比对系统符号热键（`CopySymbolicHotKeys`）给出提示；无法可靠检测时保持现状 |
| **欢迎页第 1 步下方留白** | macOS fitted sheet 不随内容变化重新调整高度，两步改为共用同一布局按较高的第 2 步定高，第 1 步内容垂直居中后上下留白 | `WelcomeOnboardingSheet` | 阶段审阅时决定是否改为分步独立呈现或压缩第 2 步行高 |
| **预览场景下模拟下载停在「下载完成」** | `PreviewDownloadTransport.install` 不写入模型文件，文件清单不变，该行一直显示完成标记；仅影响 DEBUG 预览与 `-preview-scenario`，真实安装后行会转为已安装状态 | `PreviewSupport.swift`、`ModelDownloadControl` | 预览 inventory 记录已安装 ID，或在 `.finished` 后自动确认 |
| **`⌘K` 面板列表聚焦框贴边** | 模型列表获得键盘焦点后的系统聚焦框贴住「可用模型」分组标题左缘（既有问题，本轮走查观察到） | `ModelSwitcherSheet.modelList` | 阶段 6/7 视觉走查时调整内边距 |
| **下载来源与正式清单** | 见 §1「托管模型下载来源与正式清单」：内置清单无来源，界面显示「下载暂未开放」；真实来源下载与校验 **[待实测]** | `ModelDownloadCatalog` | 另行讨论下载来源后补齐清单 |

**剩余阶段**：

- 阶段 5：实时通话陪伴态波形收窄居中并加入轻微呼吸起伏（遵循「减弱动态效果」），修正 HUD 提示句换行。
- 阶段 6：按 `copy-i18n.md` 的文案倾向整理全部中文文案（系统状态默认平实，陪伴时刻可更自然；规范以引导为主，改得更好的措辞回写规范），再抽取到各 package 的 xcstrings（`bundle: .module`，以 `.stringsdata` 检查漏词），补齐英文并上线「界面语言」选择。
- 阶段 7：用 `-preview-scenario` 按命名规范重拍 `minicpm-design/renders/` 基线并更新走查记录。

## 6. 交互规格调整带来的新缺口（2026-12-12，待排期）

来源：`minicpm-design` 本轮依据课堂 Demo 录屏复盘的交互调整；引擎侧诉求见 [反馈台账 `FB-07`–`FB-12`](integration-and-roadmap.md#43-fb-07fb-12-详细需求说明2026-12-12-交互规格调整)。以下均未实现，里程碑归属待排期。

| 缺口项 | 规格要点 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **旁路抽取与卡片先行** | 主实时模型只负责对话；提醒、延后/完成、偏好与伴随流条目在话轮边界由 `MiniCPM5` 从用户侧转写异步抽取，以卡片为准（口头确认与点击等效）；到点与回桌先出卡片，Omni 语音为增强，离开桌前或锁屏走系统通知；抽取不可用时如实说“未能记下” | `ReminderEngine.swift`、`DuplexSessionStore.swift`、`DualEngineRuntimeRouter.swift`、`TurnBasedSpecialistAdapter.swift`、`EventKitReminderSync.swift`、`PreferenceInlineStrip` | 用户侧转写（`FB-07` 先以 `SpeechAnalyzer` 流式退路实现）；并发与结构化输出（`FB-11`）；注入开口倾向（`FB-08`，非阻塞） |
| **`I13` 用户侧事实归属** | 只有用户本人话轮能产生提醒、偏好、回溯依据与完成状态；模型输出与系统音不产生；归属不确定只出待确认卡；以实际记录为准 | `DuplexSessionStore.swift`、`ReminderEngine.swift`、`MiniCPMDuplexCore` 测试 | Core 内建模归属来源（麦克风 / 系统音 / 模型输出）并补 Swift Testing；Spike 5 的 TLA+ 模型纳入 `I13` |
| **桌前感知（摄像头）** | 默认关、任意档位可开，开启即 `L1` 亮朱砂并标 `摄像头`；App 侧 `Vision` 判断在桌前 / 离开与人脸朝向；「持续倾听」档画面低频送入 Omni；帧纯内存 | `Packages/MiniCPMMacMedia`（新增摄像头采集）、`HardwareCaptureTruth`、`LiveSessionSettings.swift`、`PrivacyAndSecuritySettings.swift` | 先补 §4「摄像头实时采集」；长时低频送帧依赖 `FB-10`，此前沿用实时会话视觉节奏 |
| **离开桌前软状态** | 只停开口与主动提醒、继续按档倾听，回到桌前自动恢复，有错过事项才衔接；不属于 `L2` 硬刹车（锁屏回来仍按 `L2`） | `PresenceModels.swift`、`MacWorkspaceController.swift`、`MacSystemLifecycleMonitor.swift`（`AwayReturnSummary`） | 桌前感知信号接入；未开启桌前感知时仅由锁屏/休眠触发（现有链路扩展） |
| **对话活跃窗口、「正在想…」与「接着说」** | 活跃窗口内显示「对话中」；预期回应时说完到开口之间显示「正在想…」，超时静默回到「聆听中」；自动打断后「停下回应」原位短时变为「接着说」，截断回应定稿标「已打断」 | `LiveControlsBar.swift`、`CompanionHUDView`、`LiveConversationTimeline.swift`、`LiveModels.swift` | 「正在想…」可先用 App VAD 结束点实现（`FB-12` 非阻塞）；「接着说」依赖 `FB-09`，此前可用注入过渡 |
| **关注说明（场景人设）** | 场景人设的「主动提醒偏好」含自然语言关注说明与默认模板（久坐与疲惫、手势与实物），口头追加需确认；积极搭话档据此主动开口 | `VoiceAndPersonaSettings.swift`、`PersonaPresetItem`（`MiniCPMApp.swift`） | 人设结构增加字段并随导出导入；注入方式与 `FB-08` 一致（只请求开口） |
| **浮层终态** | 由对话拉起的卡片可用语音确认或关闭；处理后、话题转走或超时后收起；等待占位超时进入失败态并给出下一步 | `ReviewCardComponents.swift`、`ActionTraceGroupView`、`LiveHandoffSuggestionBar` | 统一卡片生命周期模型（Core）与超时 **[待实测]** |
| **本机说话人 / 面容识别研究（Spike）** | 达标前只作 `I13` 归属的辅助线索 | 新 Spike（`Packages/MiniCPMMacMedia` 或独立探针） | 以真实书桌远场、短句、外放干扰录音评估开源说话人嵌入模型（CoreML）的误识率；达标后再开放可选录入 |
