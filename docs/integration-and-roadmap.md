# MiniCPM macOS 集成路线与需求反馈闭环

本文档记录 `minicpm-macos` 与 [`minicpm-design`](../../minicpm-design/README.md)、[`omni-duplex`](../../omni-duplex/README.md) 在 2026-12-05 收敛后的工程协作边界、双轨联调路线以及面向 `omni-duplex` 的**需求反馈台账（Feedback Register）**。

> **当前战略切换**：`omni-duplex` 预集成里程碑（`F0-2` / `F0-3` / `F1-1a` / `F1-1b`）已于 `1a2346e` 封版并**停止脱离客户端的独立并行开发**；后续所有引擎协议调整与性能优化，均由本仓库在真实 macOS 桌面场景下发现的体验需求按需拉动。

---

## 1. 三仓职责与反馈闭环（2026-12-05 收敛基线）

```mermaid
flowchart LR
    DESIGN["minicpm-design\n产品规格 · I1–I10 / L1–L5\nDTCG Tokens · 23 张定稿渲染"] -->|"scripts/sync-tokens.sh\n单向同步校验后 Token"| MAC["minicpm-macos\n16G+/32G 多模型个人助手\nMiniCPM5 / MiniCPM-V / MiniCPM-o\n⌘I 检查器 · ⌥⌘P 性能监测窗"]
    OMNI["omni-duplex\n预集成已封版 1a2346e\n停止独立并行开发"] == "git submodule\nvendor/omni-duplex（显式 bump SHA）" ==> MAC
    MAC -. "真机接入 + 仿真器探索\n沉淀具体痛点入下方台账" .-> OMNI
```

| 仓库 | 当前角色 | 变更约束 |
|---|---|---|
| `../minicpm-design` | 上层产品、交互原型、不变式（`I1–I10` / `L1–L5`）与 DTCG Token 权威源 | 设计由目标体验驱动，不被引擎快照绑死；视觉样式调整先过 `node tools/tokens.mjs` 再单向同步本仓 |
| **`minicpm-macos`（本仓）** | 面向 16 GiB+（32 GiB M5 基准）的独立 macOS 桌面个人助手，承担“探索真实使用需求 + 闭环全双工真机体验”主战场 | 唯一允许 `import OmniSessionHost` 的文件固定为 [OmniDuplexAdapter.swift](../App/MiniCPM/Adapter/OmniDuplexAdapter.swift)；硬件 I/O 归 `MiniCPMMacMedia` |
| `../omni-duplex` | C++/Metal/TLA+ 全双工内核、沙盒 Helper 与 `OmniSessionHost` | 停止闭门堆功能/调优；仅当本仓台账记录明确需求并经验证后，显式 bump `vendor/omni-duplex` SHA |

---

## 2. 收敛后的产品与技术边界

1. **多模型按需分工（不限于 Omni）**：
   - 支持在同一对话流内按任务显式切换专才模型：纯文本/写脚本/长文（如 `MiniCPM5-15B-A2.5B`）、视觉/OCR/文档（如 `MiniCPM-V 4.7 1B` / `V 4.7 35B-A3B`）、全双工语音/看屏幕（如 `MiniCPM-o 4.5`）。
   - 提供一等公民切模型入口（`⌘K` 快捷选择器 + 顶栏 + 输入框旁内联胶囊），展示友好名称、能力标签与当前设备内存适配状态；遇到能力缺口时保留草稿/附件并就地一步引导切模型，**绝不静默切换模型或 `RunPlace`（`I2` / `L4`）**。
2. **现阶段纯本机、API 严格后置**：
   - 不开发任何 API Key 表单、在线请求通道或云端切换 UI；仅在 [Capabilities.swift](../Packages/MiniCPMDuplexCore/Sources/MiniCPMDuplexCore/Capabilities.swift) 与规则层保留 `RunPlace` / `I1` / `I2` 作为未来可选回退的防返工护栏。
3. **主体极简 + 两级“安静精密仪器”性能面板**：
   - 桌面伴侣浮条（`⇧⌘L`）零数字、非抢焦、无拟人；主对话区保持安静，回答末尾仅留一行等宽刻度。
   - 按需展开两级原生 `Swift Charts` 精密面板（继承 6 套“纸与器”主题、禁止赛博霓虹与卡片套卡片、缺失字段隐藏绝不补 `0`）：
     - **一级 `⌘I` 右侧微距检查器**：单轮耗时瀑布条、KV 上下文槽位条、实时 `tok/s` / `RTF` 微折线与 Hover 读数；
     - **二级 `⌥⌘P` 独立性能监测窗**：16G/32G 统一内存预算地图（权重 + KV + 编码器 + App + 余量 + 一键释放）、吞吐/延迟/热状态时间轴、同机多模型实测对照卡。
4. **16 GiB+ 主力机型与 32 GiB M5 基准治理**：
   - **16 GiB 基线（安全推理预算约 9–10.5 GiB）**：默认严格单槽常驻（`I4` 排空卸载切换），强化加载前内存估算与菜单栏“一键释放模型内存”。
   - **32 GiB+ 基准（安全预算约 21–24 GiB，以本机 Apple M5 32 GiB 为准）**：解锁 35B MoE 级多模态与超长上下文，并在 `SimulationRuntime` 内支持“在 32 GiB 本机模拟 16 GiB 上限”验证边界体验；未来可探索受明确内存预算约束的只读权重常驻池（仍严守 `I4` 单计算槽与排空栅栏）。

---

## 3. 双轨接入与验证路线

### 轨道 A：真实接入 `omni-duplex`，闭环 `F0-1`（M1 门 1–6）

1. **推进 Submodule 与 Adapter 对接（已完成）**：
   - `vendor/omni-duplex` 已推进至 `2073c3b`（包含已封版预集成基线 `1a2346e`、Stage 4 `E1` / `E2` 与 `2073c3b` 事件唤醒/SessionHost 精简）。
   - 已在 [OmniDuplexAdapter.swift](../App/MiniCPM/Adapter/OmniDuplexAdapter.swift) 补齐 `pushMedia`（图像帧传递）、`ackPlayback`（播放前沿确认，配合 `F0-2` 因果回滚）、`VisionPolicy`、`SystemPressureMonitor`、`L1VisionIndicator`、`visionFrame` 遥测、`closed.summary_metrics`、8 项必备权重目录校验、动态 `footprintBytes`、异步 `unload/suspend/resume/finish` 完成边界与 `.rejected` 非致命分流。
2. **补全 `Packages/MiniCPMMacMedia` 真实硬件链路（音频/路由/双轨录播与暂停续写已完成，连续视觉采集后续）**：
   - 已落地 `AVAudioEngine` + `VoiceProcessingIO` 外放回声消除（16 kHz 采集 + 24 kHz 环形播放、`flushPlaybackImmediately()` 打断瞬时清空、12 Hz 双轨电平采样，本机探针实测启用）；并修复 Apple Silicon `VoiceProcessingIO` 暴露 9 声道 `kAudioChannelLayoutTag_Unknown | 9` 聚合总线导致 `AVAudioConverter` 静默清零麦克风采样的缺陷（改为回调内显式单声道提取/混缩后再重采样，启动前增加 `engine.prepare()`，并在 `OmniDuplexAdapter` 保留双工必填系统前缀以防自定义人设覆盖）；
   - 已将 `mac-media-probe` 升级为 `AudioObjectAddPropertyListenerBlock` 实时路由监听（耳机切外放立即触发 `L3` 自动暂停）；
   - 已落地普通会话双轨录制与 `I5` 临时对话零句柄旁路、`I9` 7 秒撤销清理、`pauseAudioCapture` / `resumeAudioCapture` 暂停续写同一双轨录音文件，以及主窗 `DualTrackAudioPlayer` 回放接入。连续屏幕 / 相机采集及其 `L1` 送帧确认留待后续。
   - macOS Workspace（已完成并 CUA 实机验收）：普通对话使用 `Conversations/<uuid>/conversation.json`，侧栏保留 `index.json`（含多模态统计、重命名与访达入口）；宏观事件追加到 `trace.jsonl`，每次通话的 `session.json`、72 柱预存波形与双轨 PCM 独立保存，`media/` 归档图片、320px 缩略图与 PDF，主窗顶栏提供 `对话 | 流图` 宏观阶段视图；临时对话图片纯内存驻留（`TemporaryMediaVault`，严守 `I5`）。旧平铺文档与录音兼容读取并归属体积；设置「隐私与数据」内嵌异步存储管理（总占用、托管模型 `Models/` 安全删除、外部导入目录只读取消关联、会话工作区立即删除与未关联历史录音安全对账清理）。已完成真实旧录音播放/拖动 Seek 与存储盘点 CUA 实机验收；新 Workspace 布局下的真实麦克风连续录制链路 **[待实测]**。
   - 离线转写与多模态闭环（已完成并 `-sim` CUA 实机验收）：App 已接入 macOS 27 原生离线 `SpeechAnalyzer`（仅使用本机已安装资源，不触发下载、不回退联网识别；按 `(conversationID, sessionID)` 后台隔离写回并在删会话时取消）；完成历史多图暗房灯箱、PDF 系统打开与文字/实时双入口 `⌘V` 贴图（实时通话先入内存预览小卡确认防误发）；彻底移除无运行效果的 `SceneID` / `defaultScene`。本机已安装 Apple 离线语言包下的端到端中文语音识别 **[待实测]**。
3. **签名沙盒端到端验收（Finder 启动，打包已通、真实权重待实测）**：
   - 已通过 [build-signed-app.sh](../scripts/build-signed-app.sh) 生成自包含签名 `.app` 并通过 `codesign --verify --strict --deep`；下一步在真实 `.app` 中导入本地 `MiniCPM-o-4_5-gguf` 目录，对照 `../omni-duplex/docs/requirements-and-duplex-session.md` 逐项实测 M1 门 1–6 **[待实测]**。
4. **Stage 4 `E1` / `E2` App 接入（已完成）**：
   - 实时工作区支持通话中注入文字补充，暂停后可手动恢复；「高清看图」支持选图或按需通过 `ScreenCaptureKit` 截取主屏单帧，每帧最多 4 切片，可附文字。截图与图片转换仅在内存中处理；模拟模式使用合成画面，不请求屏幕录制权限。
   - `⌘I` 检查器按需显示 `visionSlices` 和音色切换耗时，未上报时不显示；模型驻留且未生成、未进入实时会话时可动态切换 WAV 参考音色或恢复默认，无须重载权重。真实模式下临时对话禁写自选音色缓存。
   - 签名沙盒中的实际屏幕录制权限、真实权重的高清送帧与音色切换 **[待实测]**。

### 轨道 B：App 体验驱动的多模型与精密性能面板验证（已完成并实机界面验证）

1. **模型档案与高保真仿真器（`Packages/MiniCPMDuplexCore`，已完成）**：
   - 已落地 `ModelProfile`（`MiniCPM-o 4.5` / `MiniCPM5 15B-A2.5B` / `MiniCPM-V 4.7 1B` / `MiniCPM-V 4.7 35B-A3B`，含 16G/32G 内存拟合与 `I4` 单槽切换）与平级 `TurnBased` 消息通道；
   - 已落地 `SimulationRuntime`（含 16 GiB 上限模拟、流式回复、能力缺口一步引导、遥测时序与本机对照表）。
2. **Chart Token 扩展与精密面板 UI（`minicpm-design` → `MiniCPMDesign` → `MiniCPMDuplexUI`，已完成）**：
   - 已在 `minicpm-design` 基于 Flexoki OKLCH 扩展 4 枚低眩光图表色（`chart-blue` / `chart-violet` / `chart-sage` / `chart-slate`，780 组对比度全过），单向同步进 `MiniCPMDesign`；
   - 已在 `MiniCPMDuplexUI` 与 `MiniCPMApp` 落地 `⌘K` 切模型 + 能力缺口一步引导、`⌘I` 原生 `Swift Charts` 右侧检查器与 `⌥⌘P` 独立性能监测窗（含 16G/32G 统一内存地图，已于浅色/深色模式真机验证）。
   - 模型内存预估、当前驻留 Helper 的实测（或模拟）占用和磁盘体积分别标记；硬件签名由 App 采样，供电变化只更新展示，不改变推理策略。通话简报按 Helper 的关闭事件会话 ID 绑定到该通录音，缺失指标不补零。[待实测] 插拔电源后的界面刷新及真实通话回放简报。

---

## 4. `omni-duplex` 需求反馈台账（Feedback Register）

> 规则：凡拟由本仓反馈回 `../omni-duplex` 的改动（无论是协议缺口、新算子特性，还是拉动既有 `F1-2`–`F2-3` / `P0–P2`），均先在此表登记来自真实 `.app` 试跑的一手现象、期望与可测量标准，经用户确认后再在 `omni-duplex` 定向修改。

| 编号 | 来源场景（App 观测） | 具体问题 / 真实诉求 | 对 `omni-duplex` 的拟议调整方向 | 关联既有规划项 | 状态 |
|---|---|---|---|---|---|
| `FB-01` | 轨道 A 实机外放 AEC + 手动/自动打断 | 检验 `VoiceProcessingIO` 外放场景下，本地已入队但未送至声卡的帧是否会被 `ackPlayback` 误判，从而影响因果裁剪字句精度 **[待实测]** | 核对 24 kHz 实际硬件播放前沿与 `ackPlayback` 样本差校准边界，必要时微调确认容差或辅助时戳 | `F0-2` / `F0-1`（门 4） | 待实测验证 |
| `FB-02` | 轨道 A/B `⌥⌘P` 统一内存地图展示 | 验证仅拿到单一 `helper_footprint_bytes` 总数是否足够向极客解释 16G/32G 下“LLM 权重 / KV / 编码器 / 声码器”各自占比 | 若用户调优确实需要分项对比，评估按需接口上报各活跃组件估计或实测常驻字节数（缺失仍省略） | `F0-3` / `P1-1` | 待实测评估 |
| `FB-03` | 轨道 B 多模型对话中途切模型 + 首音体感 | 在真实对话中穿插 `MiniCPM-o` 实时语音、单工长回答或切换 `MiniCPM5` 时，测量 `ModelBundle` 热驻留与 `first_pcm_s ~1.80 s` 对流畅度的实际影响 | 依据实测切模型卡顿和开口等待体感，裁决优先拉动 `P0-1`（流式条件切片降首音）、`F1-4`（同底座 `TurnBasedSession`）还是 `P1-4`（滑窗重算优化） | `P0-1` / `F1-4` / `P1-4` | 待实测裁决 |
| `FB-04` | 同一条对话先发文字／图片，再进入全双工实时通话 | `MiniCPM-o` 需保留非语音文字／图片对话模式；客户端 `ModelCatalog.omni45` 已声明 `.turnBasedText` / `.turnBasedVisionDocs`，真实 Helper 尚未支持 | 补齐单轮非语音生成和上下文预填 RPC，将前置文字／图片历史按原顺序无损预填进后续全双工会话的 KV Cache | `F1-4` | 待引擎实现；客户端继续按能力交集放行 |

---

## 5. 当前阶段基线与下一步计划（2026-12-07 · 待微调确认后执行）

### 本轮已落地并验证的基线
- **每会话独立 Workspace 与宏观 Trace**：独立目录化持久化（`conversation.json` / `trace.jsonl` / `sessions/` / `media/`）、多段通话并存不覆盖、旧格式兼容与体积对账、顶栏 `对话 | 流图` 宏观阶段卡片流；彻底移除 `SceneID`。
- **双轨回放、离线转录与多图闭环**：72 柱波形预存、2 字节对齐 PCM 精确 Seek（点击/拖拽/悬停时间预览 + 点转写跳秒 + 气泡本体高亮）、原生离线 `SpeechAnalyzer` 按需转写、历史图片/PDF 归档与多图暗房灯箱、文字框与实时通话双入口 `⌘V` 贴图（实时先预览确认）、侧边栏多模态统计/重命名/访达打开，以及「隐私与数据」页内嵌存储管理。
- **端侧模型切换与信息展示增强（#2 / #5 / #3 / #4）**：全端统一「预估 / 实测 / 模拟 / 磁盘」内存与体积口径（未载入不画假绿条）；`⌘I` / `⌥⌘P` 接入真实硬件与供电签名（`Apple M5 · 32 GiB · Metal · 插电`）、视觉与 `n_ctx`/KV 子模块态；通话回放卡新增逐通单行端侧实测简报；`⌘K` 切槽面板新增 6 pt 统一内存预算尺、悬停/方向键预览与超限原因说明、文件态与内存态分离、直接载入/释放内存；设置「模型」页新增默认关闭的「打开应用时自动载入上次模型」开关。
- **自动化验证基线**：`MiniCPMDuplexCore` 52/52、`MiniCPMMacMedia` 29/29、`MiniCPMDesign` / `MiniCPMDuplexUI` / `xcodebuild analyze` 均 0 warnings；已签名重装 `/Applications/MiniCPM.app` 并通过 CUA 实机复验。

### 下一步计划（暂停执行，待本轮补充微调后依次推进）
1. **本轮体验补充微调（优先，等待用户反馈项）**：依据真机日常使用手感收口细节交互与文案，并补测暂未实机覆盖的三项边界（已安装 Apple 离线语音包的端到端中文转录、插拔电源瞬时刷新、开启冷启动自动载入真实权重 **[待实测]**）。
2. **`FB-04`：`MiniCPM-o` 非语音图文模式 + 上下文无损交接进实时通话**：
   - 在 `omni-duplex` 补齐单轮非语音文字/图片生成与历史上下文预填 RPC（或客户端先按明确设计方案衔接），打通「先用文字/图片铺垫 → 直接切入全双工实时语音续聊」的真实模式闭环。
3. **本机托管模型自动下载与资产管理闭环**：
   - 基于已预留的 `Application Support/MiniCPM/Models/<model-id>/` 目录与存储管理框架，接入多模型自动下载/断点续传/校验流程（并与 `⌘K` 文件态、「模型」设置页及「隐私与数据」存储清理打通）。
4. **多专才后端接入与端侧观测深化（按需选做）**：
   - 接入 `MiniCPM5`（纯文本/脚本/长文）与 `MiniCPM-V`（高精度视觉/OCR/文档）真实推理后端；
   - 视需要补齐顶栏「本机处理」隐私自检 Popover、`⌥⌘P` 跨重启持久化的本机多模型跑分基线，以及 `FB-01`–`FB-03` 真实权重实测（M1 门 1–6）。
