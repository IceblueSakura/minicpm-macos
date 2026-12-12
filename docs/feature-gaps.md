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

以下组件已在代码库中保持可编译状态，待对应后端或采集能力接通后按需挂载（`ActionTraceGroupView`、`InlineReminderCardView`、`ConversationOverlayStrip` 与 `LiveHandoffSuggestionBar` 已正式挂载至主对话区）：

| 组件 / 文件 | 用途 | 挂载前提与接入点 |
|---|---|---|
| `PreferenceInlineStrip`（`ReviewCardComponents.swift`） | 对话内全局个人偏好胶囊条（行内编辑与随时撤销） | 「个人偏好记忆」引擎接通后，接入真实 `AppPreferences.globalPreferences` 读写 |
| `OCRConfidenceCallout`（`ReviewCardComponents.swift`） | 扫描件/票据低把握琥珀标黄表格卡片 | `TurnBasedSpecialistAdapter` 输出结构化表格/数值 span 后，对 `MiniCPM-OCR 1.0` 结果挂载 |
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
| **摄像头实时采集** | 桌前感知低帧率纯内存 `AVCaptureSession` + `Vision` 采集、摄像头设备选择、`HardwareCaptureTruth.cameraSending` (`L1`) 与摄像头权限体检已落地（真机摄像头实采与连续互通相机 **[待实测]**）；实时通话内 1 fps 摄像头画面持续送模待接通 | `MacCameraPresenceSensor.swift`、`LiveSessionSettings.swift`、`PrivacyAndSecuritySettings.swift` | 实时通话控制条「画面」菜单接入摄像头送帧与 `FB-10` 长时低频送帧 |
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
| **续传跨重启不并入同一条联网记录** | `I7` 要求暂停后续传追加到同一下载任务；当前任务 ID 只在本次运行内保留，退出应用后再「继续下载」会新建一条记录 | `ModelDownloadCenter.logTaskIDs`、`NetworkActivityLog` | 将任务 ID 与未下完文件一同持久化（如写入 `.partial/<id>/` 旁的元数据） |
| **全局快捷键无法发现跨应用冲突** | Carbon `RegisterEventHotKey` 对其他进程已注册的同一组合仍返回成功（实测两个实例同时注册 `⇧⌘L` 均成功），「已被其他应用占用」提示只在本进程注册失败时出现 | `GlobalHotKeyCenter.register` | 评估录制时比对系统符号热键（`CopySymbolicHotKeys`）给出提示；无法可靠检测时保持现状 |
| **欢迎页第 1 步下方留白** | macOS fitted sheet 不随内容变化重新调整高度，两步改为共用同一布局按较高的第 2 步定高，第 1 步内容垂直居中后上下留白 | `WelcomeOnboardingSheet` | 阶段审阅时决定是否改为分步独立呈现或压缩第 2 步行高 |
| **预览场景下模拟下载停在「下载完成」** | `PreviewDownloadTransport.install` 不写入模型文件，文件清单不变，该行一直显示完成标记；仅影响 DEBUG 预览与 `-preview-scenario`，真实安装后行会转为已安装状态 | `PreviewSupport.swift`、`ModelDownloadControl` | 预览 inventory 记录已安装 ID，或在 `.finished` 后自动确认 |
| **`⌘K` 面板列表聚焦框贴边** | 模型列表获得键盘焦点后的系统聚焦框贴住「可用模型」分组标题左缘（既有问题，本轮走查观察到） | `ModelSwitcherSheet.modelList` | 阶段 6/7 视觉走查时调整内边距 |
| **下载来源与正式清单** | 见 §1「托管模型下载来源与正式清单」：内置清单无来源，界面显示「下载暂未开放」；真实来源下载与校验 **[待实测]** | `ModelDownloadCatalog` | 另行讨论下载来源后补齐清单 |

**剩余阶段**：

- 阶段 5（已完成）：陪伴态波形收窄到阅读列一半并在「聆听中」轻微呼吸起伏（`TimelineView` 驱动，「减弱动态效果」下静止）；浮条占位提示句缩短避免孤字换行。同轮完成第一类对齐：模型就绪词、实时状态词与通话内倾听方式（「一直在听 / 按住说话」）统一由 `RuntimeCopy` 提供，侧栏底部与工具栏状态点区分「尚未安装模型」，提醒按钮统一为「延后 10 分钟 / 完成 / 取消提醒」，设置「专注通话」改称「实时会话」。
- 阶段 6：按 `copy-i18n.md` 的文案倾向整理全部中文文案（系统状态默认平实，陪伴时刻可更自然；规范以引导为主，改得更好的措辞回写规范），再抽取到各 package 的 xcstrings（`bundle: .module`，以 `.stringsdata` 检查漏词），补齐英文并上线「界面语言」选择。
- 阶段 7：用 `-preview-scenario` 按命名规范重拍 `minicpm-design/renders/` 基线并更新走查记录。

## 6. 交互规格调整带来的新缺口（2026-12-12，待排期）

来源：`minicpm-design` 本轮依据课堂 Demo 录屏复盘的交互调整；引擎侧诉求见 [反馈台账 `FB-07`–`FB-12`](integration-and-roadmap.md#43-fb-07fb-12-详细需求说明2026-12-12-交互规格调整)。

| 缺口项 | 当前进展与规格要点 | 相关文件 / 符号 | 下一步补全依赖 |
|---|---|---|---|
| **旁路抽取与卡片先行** | 卡片先行（App 侧）已落地：`evaluateDueRemindersWithDelivery` 按在桌前/离开桌前或锁定路由到 `.overlayCard`（主窗与伴侣浮条直接呈现到点提醒卡，不依赖模型开口）或 `.systemNotification`；旁路异步抽取管线（从用户侧转写交 `MiniCPM5` 抽取提醒/偏好）尚未接入 | `ReminderEngine.swift`、`DuplexSessionStore.swift`、`CompanionHUDView.swift`、`MacCompanionPanelController.swift`、`MacSystemLifecycleMonitor.swift` | 用户侧转写（`FB-07` 先以 `SpeechAnalyzer` 流式退路实现）；并发与结构化输出（`FB-11`）；注入开口倾向（`FB-08`，非阻塞） |
| **`I13` 用户侧事实归属** | Core 侧已落地：`UtteranceAttribution` 贯通 `handleSpokenOverlayResponse`、`recordFactReminderFromUtterance`、`recordFactPreferenceFromUtterance` 与 `recordAmbientRecallFromUtterance`（仅 `.userMicrophone` 可写入，`.modelOutput`/`.systemAudio` 拒绝，`.uncertain` 仅出待确认卡，`I5` 临时对话阻断，HUD 提醒卡以权威 `ReminderStore` 为准）并补齐 Swift Testing | `ConversationOverlayModels.swift`、`PresenceModels.swift`、`DuplexSessionStore.swift`、`DeskPresenceAndAttributionTests.swift` | 接入真实旁路抽取时将识别结果归属来源透传至上述入口；Spike 5 的 TLA+ 模型纳入 `I13` |
| **桌前感知（摄像头）** | App 侧采集与检测已落地：`MacCameraPresenceSensor`（`AVCaptureSession` + `Vision` 人脸朝向与上半身检测，纯内存零落盘）、`MediaDeviceCatalog` 摄像头选择、`HardwareCaptureTruth.cameraSending`（任意在场档位均按 `L1` 亮朱砂）、锁屏/应用锁/会议退让/过热临界自动停采、设置「实时与在场 › 桌前感知与设备」与「隐私与安全 › 摄像头权限」、`MiniCPM.entitlements` 与 `NSCameraUsageDescription` 已就位（真机摄像头权限弹窗与检测精度 **[待实测]**） | `MacCameraPresenceSensor.swift`、`MacAudioHost.swift`、`LiveSessionSettings.swift`、`PrivacyAndSecuritySettings.swift`、`CameraPresenceSensorTests.swift` | 持续倾听档画面低频送入 Omni 依赖 `FB-10`；真机摄像头权限、连续互通相机与耗电实测 **[待实测]** |
| **离开桌前软状态** | App 侧已落地：`DeskPresenceState`（`.present`/`.away(since:)`，初始防抖 20 秒 **[待实测]**）、`LiveTurnState.away`（「离开桌前」青瓷降透明 + 平静波形）、离开时停开口且到点提醒改走系统通知、回到桌前自动恢复（非 `L2` 硬刹车；无错过事项保持静默，有错过提醒才出非硬刹车回桌汇总；锁屏仍按 `L2` 人工确认） | `PresenceModels.swift`、`LiveDuplexController.swift`、`DuplexSessionStore.swift`、`LiveStatusComponents.swift`、`CompanionHUDView.swift`、`DeskPresenceAndAttributionTests.swift` | 防抖时长与回桌衔接体验真机调优 **[待实测]** |
| **对话活跃窗口、「正在想…」与「接着说」** | App 侧前两项已落地：`LiveTurnState.thinking`（「正在想…」，初始超时 8 秒 **[待实测]**）与 `conversationActiveSecondsRemaining`（「对话中」标记，持续倾听可见、专注会话不另标，初始 30 秒 **[待实测]**）已接入 Core、控制条、伴侣浮条与陪伴态；「接着说」与截断定稿标「已打断」尚未接入 | `LiveDuplexController.swift`、`LiveStatusComponents.swift`、`LiveControlsBar.swift`、`CompanionHUDView.swift`、`ConversationWindowTests.swift` | 「接着说」依赖 `FB-09`（此前可用注入过渡）；`FB-12` 落地后可进一步收紧「正在想…」判定 |
| **关注说明（场景人设）** | App 侧已落地：`PersonaPresetItem`（含 `attentionNotes`、`AttentionNoteTemplate` 默认模板「久坐与疲惫 / 手势与实物」、兼容旧 JSON 解码、脱敏导出导入）、设置「声音与人设 › 可以主动开口的情况」、按开口尺度区分的提示词拼装与口头追加确认回调已贯通 | `PersonaPresetModels.swift`、`VoiceAndPersonaSettings.swift`、`LiveSessionSettings.swift`、`MiniCPMApp.swift`、`OverlayAndPersonaTests.swift` | 实时通话内口头触发抽取依赖旁路抽取与用户侧转写（`FB-07`）；主动开口注入时机待 `FB-08` 实机调优 **[待实测]** |
| **浮层终态** | App 侧统一模型已落地：`ConversationOverlayController` + `DuplexSessionStore` 覆盖语音等价（含 `I13` 归属校验与 `L2` 硬刹车保护）、处理/转话题/超时自动收起（待确认绝不自动执行且在 `RetrievableCollapsedOverlaysStrip` 可找回）、等待占位超时转失败态，以及专才派发超时（初始 45 秒 **[待实测]**） / 故障 / 历史解码终态收口；`ConversationOverlayStrip` 与 `LiveHandoffSuggestionBar` 已挂载至主工作区 | `ConversationOverlayModels.swift`、`SpecialistDispatchModels.swift`、`DuplexSessionStore.swift`、`ReviewCardComponents.swift`、`LiveWorkspaceView.swift`、`OverlayAndPersonaTests.swift` | 各项超时阈值实机校准 **[待实测]**；用户侧实时转写接通后将语音输入直连 `handleSpokenOverlayResponse` |
| **本机说话人 / 面容识别研究（Spike）** | 未启动：达标前只作 `I13` 归属的辅助线索 | 新 Spike（`Packages/MiniCPMMacMedia` 或独立探针） | 以真实书桌远场、短句、外放干扰录音评估开源说话人嵌入模型（CoreML）的误识率；达标后再开放可选录入 |
