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
   - 已落地 `AVAudioEngine` + `VoiceProcessingIO` 外放回声消除（16 kHz 采集 + 24 kHz 环形播放、`flushPlaybackImmediately()` 打断瞬时清空、12 Hz 双轨电平采样，本机探针实测启用）；
   - 已将 `mac-media-probe` 升级为 `AudioObjectAddPropertyListenerBlock` 实时路由监听（耳机切外放立即触发 `L3` 自动暂停）；
   - 已落地普通会话双轨录制与 `I5` 临时对话零句柄旁路、`I9` 7 秒撤销清理、`pauseAudioCapture` / `resumeAudioCapture` 暂停续写同一双轨录音文件，以及主窗 `DualTrackAudioPlayer` 回放接入。连续屏幕 / 相机采集及其 `L1` 送帧确认留待后续。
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

---

## 4. `omni-duplex` 需求反馈台账（Feedback Register）

> 规则：凡拟由本仓反馈回 `../omni-duplex` 的改动（无论是协议缺口、新算子特性，还是拉动既有 `F1-2`–`F2-3` / `P0–P2`），均先在此表登记来自真实 `.app` 试跑的一手现象、期望与可测量标准，经用户确认后再在 `omni-duplex` 定向修改。

| 编号 | 来源场景（App 观测） | 具体问题 / 真实诉求 | 对 `omni-duplex` 的拟议调整方向 | 关联既有规划项 | 状态 |
|---|---|---|---|---|---|
| `FB-01` | 轨道 A 实机外放 AEC + 手动/自动打断 | 检验 `VoiceProcessingIO` 外放场景下，本地已入队但未送至声卡的帧是否会被 `ackPlayback` 误判，从而影响因果裁剪字句精度 **[待实测]** | 核对 24 kHz 实际硬件播放前沿与 `ackPlayback` 样本差校准边界，必要时微调确认容差或辅助时戳 | `F0-2` / `F0-1`（门 4） | 待实测验证 |
| `FB-02` | 轨道 A/B `⌥⌘P` 统一内存地图展示 | 验证仅拿到单一 `helper_footprint_bytes` 总数是否足够向极客解释 16G/32G 下“LLM 权重 / KV / 编码器 / 声码器”各自占比 | 若用户调优确实需要分项对比，评估按需接口上报各活跃组件估计或实测常驻字节数（缺失仍省略） | `F0-3` / `P1-1` | 待实测评估 |
| `FB-03` | 轨道 B 多模型对话中途切模型 + 首音体感 | 在真实对话中穿插 `MiniCPM-o` 实时语音、单工长回答或切换 `MiniCPM5` 时，测量 `ModelBundle` 热驻留与 `first_pcm_s ~1.80 s` 对流畅度的实际影响 | 依据实测切模型卡顿和开口等待体感，裁决优先拉动 `P0-1`（流式条件切片降首音）、`F1-4`（同底座 `TurnBasedSession`）还是 `P1-4`（滑窗重算优化） | `P0-1` / `F1-4` / `P1-4` | 待实测裁决 |
