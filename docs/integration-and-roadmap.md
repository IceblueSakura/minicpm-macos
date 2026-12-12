# Sidelamp 工程集成现状、悬空接线对照与反馈闭环

本文是 `minicpm-macos` 仓库唯一的**工程实现状态、两阶段发布战略、双引擎落地决策与技术反哺闭环**权威文档。产品定位、安全不变式（`I1–I13` / `L1–L5`）与视觉/交互定版规范以 [`minicpm-design` 需求核对总表](../../minicpm-design/docs/product/requirements-checklist.md) 为唯一权威，本文不重复定义产品规则。全量功能缺口与按里程碑分层的补全清单见 [功能缺口台账](feature-gaps.md)。

---

## 1. 三仓职责、两阶段发布战略与硬件基准

### 1.1 两阶段社区发布战略与 32 GiB+ 首版门槛
本实现仓承担“从 OpenBMB + Apple 生态优势出发打造社区旗舰代表作，并通过高频真机使用反哺模型与推理层演进”的工程落地，采用**两阶段聚焦发布**与**32 GiB+ 首版完整体验门槛**：

- **硬件基准收口**：首阶段（`v0.5` / `v1.0`）直接锁定 **Apple Silicon 32 GiB+ UMA** 为完整体验前提，先不编写复杂的 16 GiB 多档内存降级编排，把研发精力集中于打穿「Omni 全天候常驻不断线 + `llama.cpp-omni` LES 专才流式并发并在回合末 `park_expert_memory()` 归还 Metal 缓冲驻留」的旗舰体验。
- **阶段一 · `v0.5` 社区技术预览版（核心架构已合入，收口下载/路由与真机联合压测）**：
  1. 置顶「今日（伴随流）」+ 独立专题对话 + 零落盘临时对话（**已落地**）；
  2. 现役 `MiniCPM-o` 实时陪伴（持续倾听 / 轻量唤醒态框架 / 静默待命 + 通用按住说话状态机；默认克制观察者 + 背景纯内存不落盘 + 可选 24h 纯文本回顾极客开关，**已落地**）；
  3. 独立 `sidelamp-turnbased-helper` 接入 `llama.cpp-omni` LES 三专才（`MiniCPM-V 4.7` / `MiniCPM-OCR 1.0` / `MiniCPM5`）+ `DualEngineRuntimeRouter` 常驻并发路由 + 回答上方默认轻盈单行折叠派发行 + 截屏交付（**主链已落地并完成 M5 32 GiB 三模型单测，自动路由启发式、圈注合成与双 Helper 同跑压测收口中**）；
  4. 宿主侧混合双轨定时提醒（短时本机语境提醒 + 长期/周期 Apple Reminders `EventKit` 写入与本机通知，**基础闭环已落地**）；
  5. `⌥⌘P` 独立诊断与性能窗 + 脱敏诊断反馈包 + 托管模型下载器（暂停 / 继续、断点续传、校验、联网记录，**已落地**；正式下载来源待定，真实来源下载 **[待实测]**）+ 开发者模式下的本地模型目录/GGUF 导入与书签记忆（**已落地**）。
- **阶段二 · `v1.0` 全天候时间感知旗舰版**：
  1. 极低功耗本地「轻量唤醒」声学门控管线与完整三档在场平滑切换（当前已具三档状态机、会议退让与供电/温控降档，声学唤醒模型待接入）；
  2. 接入下一代 **Time-Aware Omni**，落地全部 4 项高阶时间感知闭环（对话式延后/销项与礼貌时机、隐式承诺捕捉、离座回桌衔接、时间锚点回溯与节律感知）；
  3. 完整混合双轨提醒 + Apple Reminders 双向离座兜底与冲突同步；
  4. **`Sidelamp`** 正式品牌资产、方案 A 矢量 Logo / AppIcon 与温润视觉微调（**已提前在 `v0.5` 落地**，备选方案 B 保留在设计仓）。
- **次级工具与延伸技能池（不占主线精力）**：独立隐私脱敏浮动窗（保留已有入口作为次级工具）、相册分拣、个人文件夹整理、邮件草稿、系统音共听、本地视频时间戳精看、自定义音色即时克隆、iCloud 加密同步、应用隐私锁。

### 1.2 三仓协作拓扑

```mermaid
flowchart LR
    DESIGN["minicpm-design\n产品规格 · I1–I13 / L1–L5\n1,600 组 OKLCH 门禁 Tokens"] -->|"scripts/sync-tokens.sh\n单向导出 Colors.xcassets"| MAC["minicpm-macos\nSidelamp macOS 27 原生桌面壳\n单一 SwiftUI 渲染 · 双 Helper 常驻"]
    LCPP["tc-mb/llama.cpp-omni (7bee433 · tag b301)\n已内置 LES MiniCPM5 / V 4.7 / OCR"] ==>|"锁定上游"| OMNI
    OMNI["omni-duplex\nMiniCPM-o 全双工 · TLA+ 内核\nmacos/TurnBasedHelper 专才 Helper"] == "vendor/omni-duplex Submodule（OmniSessionHost）\n+ 预构建双 Helper 重签入包" ==> MAC
    MAC -.->|"真实集成痛点登记至\n第 4 节反馈台账"| OMNI
```

- **App / 引擎拆分开发决策（2026-12-12）**：引擎（`omni-duplex-helper`、`OmniSessionHost`，以及迁入后的 `sidelamp-turnbased-helper`）统一在 `../omni-duplex` 独立开发；本仓只通过 `vendor/omni-duplex` submodule 锁定源码版本并链接 `OmniSessionHost`，Helper 可执行文件由引擎仓预构建后经 `scripts/build-signed-app.sh --helper … --turnbased-helper …` 重签入包，本仓构建不再编译引擎。已于同日完成迁移：`Helpers/TurnBasedHelper/` 迁至 `omni-duplex/macos/TurnBasedHelper/`（引擎仓 `AGENTS.md` 同步改为单一本地推理引擎定位），`build-signed-app.sh` 移除 `LLAMA_CPP_OMNI_DIR` 源码构建回退、默认取 `../omni-duplex/build/{native,turnbased}/` 预构建产物。当前锁定版本以 `vendor/omni-duplex` submodule 指针为准。
- **单仓唯一边界**：`App/MiniCPM/Adapter/OmniDuplexAdapter.swift` 是唯一允许 `import OmniSessionHost` 的文件；`DualEngineRuntimeRouter` / `TurnBasedSpecialistAdapter` / `TurnBasedHelperHost` 隔离于 `App/MiniCPM/Adapter/`；硬件采集与路由/会议竞争监控归 `MiniCPMMacMedia`；业务状态机、伴随流、提醒与预算估算归 `MiniCPMDuplexCore`；视图骨架归 `MiniCPMDuplexUI`。

---

## 2. 当前工程落地 vs. 剩余待补齐对照表（诚实状态）

> 以下对照如实记录 `main` 当前代码实现与 `Sidelamp` 定版规格之间的接线状态；按里程碑拆解的完整缺口与待挂载 UI 组件清单见 [功能缺口台账](feature-gaps.md)。

| 能力域 | UI / 状态容器位置 | 当前落地程度 | 说明与后续接入依赖 |
|---|---|---|---|
| **Sidelamp 品牌资产 / 3 表面 × 4 强调色 / 字体 / 圆润波形** | `MiniCPMDesign`、`BrandMark`、`SidelampMenuBarIcon`、`AppIcon.icon`、`FontRegistry` | **已真机闭环** | 方案 A 矢量弧罩 Logo、Liquid Glass `AppIcon.icon`、三档菜单栏图标、`.round` 圆润双轨波形与 1,600 组 OKLCH 门禁已落地；`3 表面 × 4 强调色` 与系统强调色正交解耦（零 `AppleAccentColor` 探测）；用户可见 `Sideband` 文案已全面迁移为 `Sidelamp` |
| **置顶「今日（伴随流）」+ 专题对话 + 7 秒撤销** | `ConversationPersistenceStore`、`ConversationSidebarView`、`AmbientTimelineComponents` | **已真机闭环** | 侧栏固定置顶「今日（伴随流）」（禁止普通删除 `I9`，仅允许清空/清理旧记录），按时段柔和分隔（上午/中午/下午/晚间），支持 `I5` 临时旁路、`I9` 7 秒撤销与会话级存储管理 |
| **音频 AEC / `L3` 路由暂停 / RAM 伴随听 / 会议退让 / 三轨录播** | `MiniCPMMacMedia`、`MacAudioHostAdapter`、`MacWorkspaceController` | **核心闭环（离线转写真机权重待测）** | 已落地 `.ambientRAMOnly` 零落盘伴随采集与 30s RAM 环形缓冲（锁屏/退让清零）、专注通话独立三轨开关（`AudioTrackRetentionPolicy` + `I5` 物理旁路）、CoreAudio `AudioContentionMonitor` 外部会议/通话检测与显式 `resumeAfterContention()`、`VoiceProcessingIO` 9 声道混缩修复与 `L3` 切外放瞬停；真实权重下中文离线 `SpeechAnalyzer` **[待实测]** |
| **双引擎常驻路由（`Omni` × `sidelamp-turnbased-helper` LES 三专才）** | `DualEngineRuntimeRouter`、`OmniDuplexAdapter`、`TurnBasedSpecialistAdapter`、`omni-duplex/macos/TurnBasedHelper` | **主链已落地（单引擎 M5 32 GiB 已实测；双 Helper 同跑与下载器待补）** | `MiniCPMApp` 已以 `DualEngineRuntimeRouter(omni:turnBased:)` 驱动 `DuplexSessionStore`（`supportsCoResidentSpecialists = true`，开启 `.turnBasedText` / `.turnBasedVisionDocs`）；支持导入 Omni 目录及 `MiniCPM5` / `V 4.7` / `OCR` 专才目录或 `.gguf` 文件并分模型记忆书签；`MiniCPM-SALA 9B` 诚实标注 `后续版本开放`；`build-signed-app.sh --turnbased-helper` 非沙盒双 Helper 签名实测通过；托管在线下载器与复杂路由启发式待补齐 |
| **三档在场 + 混合双轨提醒 + EventKit + 按需 HUD** | `MacMenuBarView`、`MacCompanionPanelController`、`CompanionHUDView`、`EventKitReminderSync`、`MacSystemLifecycleMonitor` | **v0.5 主线已闭环（本地声学唤醒模型归入 `v1.0`）** | 菜单栏、设置页与伴侣 HUD 统一走 `MacWorkspaceController.selectPresenceMode` 与 `confirmReturnToContinuousAmbient`；支持 IOKit 供电 / `thermalState` 降档、锁屏/解锁离座汇总（`AwayReturnSummary`、`L2`/`I8`）、纯内存 24h 纯文本回顾开关（默认关）、短时本机提醒 + `EventKit` 长期/周期写入 + `UNUserNotificationCenter` 锁屏脱敏通知；极低功耗本地「轻量唤醒」声学门控留待 `v1.0` |
| **回答上方默认单行折叠专才派发行** | `ActionTraceGroupView`、`LiveConversationTimeline`、`TurnBasedSpecialistAdapter` | **已接通并默认展示** | 与 `isDeveloperMode`（开发者模式） 解耦（`I12`），默认呈现轻盈单行折叠派发行（如 `已请 MiniCPM-V 4.7 细看局部画面`、`已请 MiniCPM-OCR 提取表格`、`已请 MiniCPM5 深度思考`）及 OCR 低把握数值提示；`tok/s` 与耗时仍严格受 `showsTechInfo` 门控 |
| **极简双栏主窗 + `⌥⌘P` 诊断与性能窗** | `MacMainWindowView`、`PerformanceMonitorView` | **已真机闭环** | 主窗无右侧 `.inspector`；工具栏与菜单栏统一使用指针负载仪表 `LoadGaugeSymbol`；`⌥⌘P` 聚合展示真实 Mach `phys_footprint`（缺失省略不补 `0`）并导出 3 文件脱敏诊断目录 |
| **独立隐私脱敏浮动窗（次级工具）** | `LocalRedactionView`、`local-redaction` SwiftUI 窗口 | **交互可用（视觉自动识别悬空）** | 独立 SwiftUI `.windowLevel(.floating)` 默认置顶可切换；支持文本正则脱敏 + 内存对照表、手动矩形遮罩与 EXIF/GPS 剥离导出；Apple `Vision` 自动识别遮罩待接通 |
| **均衡 8 页原生设置** | `MacSettingsView` 及 7 个子页 | **与 `v0.5` 主线对齐** | `实时与在场` 含三档在场/开口尺度/会议退让/供电温控；`模型与运行` 含五款已开放模型 + `SALA 9B`（后续开放）+ 在场感知空闲自动释放；`隐私与安全` 含纯内存伴随说明、24h 纯文本回顾、主动通话三轨留存与 EventKit 权限只读查询；`数据与同步` 含 Apple 提醒同步、活跃提醒管理与伴随流清空；未接通项诚实标为「暂未开放」 |

---

## 3. 双引擎工程实证结果与 Spike 1–5 进展

### 3.1 `sidelamp-turnbased-helper` 实机测量结果（Apple M5 · 32 GiB UMA）

基于 `tc-mb/llama.cpp-omni`（`7bee433` / `tag: b301`）静态构建的独立进程 `sidelamp-turnbased-helper`（源码现位于 `omni-duplex/macos/TurnBasedHelper`）（`BUILD_SHARED_LIBS=OFF`、`GGML_METAL=ON`、`GGML_METAL_EMBED_LIBRARY=ON`，产物为 `8.3 MB` 单文件 arm64 Mach-O，`otool -L` 仅依赖 Apple 系统库，与 `omni-duplex-helper` 零动态库冲突），已在 Apple M5 32 GiB 真机完成全部 3 类专才端到端实测（均以 exit code `0` 退出）：

| 实测模型（权重形态） | 加载耗时 / 加载后 `phys_footprint` | 生成速度 & 编码耗时 | `park_expert_memory()` / 峰值与卸载实测 | 关键工程观察 |
|---|---|---|---|---|
| **`MiniCPM5 15B-A2.5B`**<br>`LCO-MiniCPM5-15B-A2_5B-Q3_gud.gguf`（6.8 GB MoE LES，27 层 × 160 专家，top-16） | `291.8 ms`<br>`185.8 MB`（启动态 `19.5 MB`，`les_active=true`，`moe_slot_bank=160`，`decode_window=32`） | 常规回合：**35.7 tok/s**（`35.69 tok/s`，TTFT `327.7 ms`）<br>深度思考回合：**32.2 tok/s**（`32.20 tok/s`，`--thinking keep` 流式 `<think>` + 正文） | 回合末释放 **1,320 MiB** Metal 缓冲驻留；`unload_model` 后 `phys_footprint` 回落至 `62.3 MB` | `llama.cpp-omni` `7bee433`（`ggml-metal-device.m:1731-1732`）为避免 GPU 零页缺页，park 时保留宿主 VM 页提交（`phys_footprint` 维持 `1.46 GiB`）但立即释放 `1,320 MiB` Metal 驻留；`cancel_turn` 中断后亦正确 park |
| **`MiniCPM-OCR 1.0`**<br>`MiniCPM-OCR-1_0-Q8_0.gguf` + `mmproj-model-f16-4x.gguf`（内存 base64 图像） | `762.9 ms`<br>`1.10 GiB` | **87.0 tok/s**（`87.03 tok/s`）<br>`vision_encode_ms = 1145.5 ms` | 运行态 `phys_footprint = 1.13 GiB`（`1,215,072,440 B`）；`shutdown` 前 `75.6 MB` | 采样循环实时记录数字 span 最小 softmax 概率：准确检出真实错读 `"60,721"`（`min_prob=0.723`，`low_confidence=true`），正确数字 `"21"` / `"1969"` / `"10"` 置信度 `0.9997–1.0000` |
| **`MiniCPM-V 4.7 35B-A3B`**<br>`MiniCPM-V-4_7-35B-A3B-mix_q3gud_im-LES.gguf`（15.5 GB MoE LES）+ `mmproj-model-f16.gguf` | `989.5 ms`<br>`1.48 GiB` | **19.3 tok/s**（`19.26 tok/s`）<br>`vision_encode_ms = 3197.9 ms` | 峰值 `phys_footprint` **3.34 GiB**（`3,586,789,816 B`）；回合末释放 **1,980 MiB** Metal 缓冲驻留；`unload_model` 回落至 `103.1 MiB` | 35B 旗舰多模态 MoE 在 LES 下以 3.34 GiB 峰值跑出 19.3 tok/s，为 32 GiB Mac 与常驻 Omni 并存留出充足 UMA 余量 |

> **尚未实测的边界说明 `[待实测]`**：上述 3 组实测为 `sidelamp-turnbased-helper` 单进程真机数据；**`omni-duplex-helper` 载入真实 `MiniCPM-o 4.5` 全模态权重的同时并发派发 35B Vision / 15B LES 专才**的联合长时间 UMA 压测尚需在真机挂载全套 Omni 权重后完成。

### 3.2 6 项底层工程硬决策现状
1. **非沙盒主应用 Helper Entitlements 拆分**：宿主旁路已落地并经双 Helper 公证签名冒烟验证（`App/MiniCPM.entitlements` 去沙盒、`App/MiniCPMHelper.entitlements` 空字典、`scripts/build-signed-app.sh --helper ... --turnbased-helper ...` 通过 `codesign --verify --strict --deep` 且零 `app-sandbox`/`inherit`）；上游 `vendor/omni-duplex` CMake 打包配置拆分仍在跟进（`FB-05`）。
2. **双独立 Helper 进程隔离**：`omni-duplex-helper` 与静态链接的 `sidelamp-turnbased-helper` 完全隔离，由 `DualEngineRuntimeRouter` 负责 `I4` 排空仲裁、`I6` 故障隔离与真实 `phys_footprint` 聚合。
3. **LES 原生红利与 `--thinking keep` 模板守卫**：已启用 `LLAMA_MOE_F_NOCACHE=auto`、`llama_moe_experts_geometry_from_file()`、`llama_moe_park_expert_memory()` 与 `thinking_keep=true`；`7bee433` 中 `llama_moe_slot_runtime::counters_snapshot()` 尚未导出至 C API，LES 命中率/I/O 指标按遥测诚实原则继续省略、绝不补 `0`。
4. **`MiniCPM-OCR 1.0` 与 Apple `Vision` 协同分工**：`sidelamp-turnbased-helper` 已输出 `ocr_numeric_spans` 低把握数值元数据并在派发行/动作轨迹提示复核；脱敏窗图像自动识别遮罩待接 Apple `Vision` 快路径。
5. **自定义参考音色特征提取路线**：`od_bundle_set_voice` 换裸 WAV 仍不生成 Token2Wav `PromptBundle`，需后续迁移特征提取子图至 C++/GGUF（`FB-06`）。
6. **全双工三路混音、5 分钟滑窗停顿（`P1-4`）与同模型预填**：三轨保留策略与 RAM 伴随采集已在 `MiniCPMMacMedia` 落地；Process Taps 共听混音、`4096` 窗口约第 290 单元 `~6.567 s` 因果重算停顿（`FB-03`）及 `F1-4` 预填 RPC（`FB-04`）待后续探针推进。

### 3.3 Spike 1–5 探针推进状态
1. **Spike 1（双 Helper 非沙盒公证 + 32 GiB+ LES 三专才实测）**：**主体已完成**（`sidelamp-turnbased-helper` 静态构建、M5 32 GiB 三模型实测、双 Helper Hardened Runtime 签名冒烟与 `DualEngineRuntimeRouter` App 接线均已验证；剩真实 Omni 权重 + 35B LES 联合并发长稳压测 `[待实测]`）。
2. **Spike 2（`VoiceProcessingIO` + `Process Taps` 共听与 30s 内存回录）**：**部分完成**（30s 锁安全 RAM 环形缓冲与 CoreAudio 会议竞争检测已实现并通过测试；Process Taps 排除自身 PID 系统音混音与待命功耗实测待开展 `[待实测]`）。
3. **Spike 3（三档在场监听、通用按住说话、分块时序摘要长上下文与 `PruneKv` 停顿消减）**：**宿主状态机已完成，引擎侧待推进**（三档在场与通用按住说话宿主状态机已落地；极低功耗本地「轻量唤醒」声学门控、多小时分块时序摘要与 `< 1.0 s` `PruneKv` 滑窗优化归入下一阶段）。
4. **Spike 4（公证 DMG + EventKit 提醒同步 + 桌面系统 API 与 CloudKit 实机验收）**：**EventKit 与系统工况已落地**（`EventKitReminderSync`、`UNUserNotificationCenter`、IOKit 供电/温控、会议检测与全屏 HUD 已实现；公证 DMG 实机分发、离线中文 `SpeechAnalyzer` `[待实测]`、`AXUIElement` 安全输入与非沙盒 CloudKit 闭环待实机验收）。
5. **Spike 5（并发状态机 TLA+ 闭环与规格核验）**：**待开展**（需对 `presenceMode × L1/L2/L3 × reminders`、`rollingReplay × LiveSession`、`L4 × I4`、`I9 × I5` 建 TLC 模型并验证闭环）。

---

## 4. 需求 → 模型与推理技术反哺矩阵 & `omni-duplex` 反馈台账

### 4.1 产品需求牵引下一代模型与推理层路线图

| 产品场景（本仓实测拉动） | 对下一代模型层的明确需求 | 对推理引擎（`omni-duplex` / `llama.cpp-omni`）与宿主层的明确需求 |
|---|---|---|
| **全天候三档在场 + 持续倾听** | 精准区分“对我说 / 自言自语 / 环境与视频人声”的开口门控；多小时分块时序摘要记忆 | 突破 `omni-duplex` 约 5 分钟（`4096` / 290 单元）滑窗 `~6.567 s` 重算停顿（`FB-03`）；立项验证低功耗本地唤醒门控层（ANE/CPU）与 Omni 毫秒级热切衔接 |
| **混合双轨时间提醒 + 四项高阶时间感知** | 下一代 **Time-Aware Omni**：原生绝对时钟与相对时长感知、隐式承诺提取、口头延后/销项状态追踪、开会/说话间隙礼貌避让 | 宿主侧持久化确定性调度器 + EventKit（Apple Reminders）双向离座同步（基础已落地）；锁屏/休眠唤醒时长注入协议 |
| **32 GiB+ 常驻 Omni × LES 专才并发派发** | 高准确率轻量意图路由/专才派发边界判断（何时自答 vs 派 `MiniCPM-V` / `OCR` / `MiniCPM5`）；跨模型 `ContextHandoff` 不失真 | 探索 `llama_moe_park_expert_memory()` 进一步释放宿主物理页的可选模式，并向 `include/llama.h` 导出 LES 命中率/I/O C API；评估双分叉引擎长期融合 |
| **桌前感知 + 关注说明 + 对话活跃窗口** | 依据场景人设的自然语言关注说明判断何时主动开口（久坐/疲惫、手势与实物）；结合画面中人脸朝向与语境判断“是否在对它说话”；对宿主注入的到点/回桌事件稳定开口 | 用户侧实时转写输出（`FB-07`）；注入事件的单元级开口倾向与结果可观测（`FB-08`）；持续倾听长时低频视觉输入与画面优先淘汰（`FB-10`）；`decision` 携带开口概率供超时校准与诊断（`FB-12`） |
| **旁路抽取 + 卡片先行 + 误打断恢复** | `MiniCPM5` 从转写中稳定抽取一句多件事的结构化动作（提醒/延后/完成/偏好），区分用户本人与模型自身话语（`I13`） | 专才与常驻 Omni 并发时不破坏双工实时节拍，TurnBased 协议支持受约束结构化输出（`FB-11`）；打断后从保留前缀续写（`FB-09`） |
| **玻璃机箱诊断观测（`⌥⌘P`）** | 暴露真实路由命中、专才耗时与主动开口误触/压制数据 | 真实分项 UMA `phys_footprint`（`FB-02`）、LES Hit/I/O C API、首音与滑窗耗时采集及一键脱敏反馈包 |

### 4.2 `omni-duplex` / `llama.cpp-omni` 需求反馈台账（Feedback Register）

> 凡拟向 `../omni-duplex` 或 `llama.cpp-omni` 提出修改的诉求，先在此表登记来自本仓的实测依据与可验证标准，经确认后再跨仓修改。

| 编号 | 来源场景（App 观测） | 具体问题 / 真实诉求 | 拟议调整方向 | 关联既有规划项 | 状态 |
|---|---|---|---|---|---|
| `FB-01` | 实机外放 AEC + 手动/自动打断 | 检验 `VoiceProcessingIO` 外放场景下，本地已入队但未送至声卡的帧是否会被 `ackPlayback` 误判而影响因果裁剪精度 **[待实测]** | 核对 24 kHz 实际硬件播放前沿与 `ackPlayback` 样本差校准边界，必要时微调确认容差或辅助时戳 | `F0-2` / `F0-1`（门 4） | 待实测验证 |
| `FB-02` | `⌥⌘P` 统一内存地图展示 | 验证仅拿到单一 `helper_footprint_bytes` 总数是否足够解释 32 GiB+ 下“LLM / KV / 编码器 / 声码器”各自占比；此外 `llama.cpp-omni` `7bee433` 的 `llama_moe_slot_runtime::counters_snapshot()` 尚未导出 C API | 评估按需接口上报各活跃组件估计或实测常驻字节数，并在 `llama.cpp-omni` 导出 LES slot hit/I/O 统计 C API（缺失仍省略） | `F0-3` / `P1-1` | 待实测评估 |
| `FB-03` | 多模型切换 + 首音与长会话体感 | 测量 `ModelBundle` 切换与 `first_pcm_s ~1.80 s`、以及 `4096` 窗口约第 290 单元 `~6.567 s` 滑窗停顿的实际影响 | 依据实测裁决优先推进 `P0-1`（流式切片降首音）、`F1-4` 还是 `P1-4`（`PruneKv` 滑窗水位/后台重算） | `P0-1` / `F1-4` / `P1-4` | 待实测裁决 |
| `FB-04` | 同对话先图文铺垫，再切实时通话 | `MiniCPM-o` 需支持先发文字/图片后再将历史原序无损预填进全双工 KV | 补齐 `F1-4` 同权重单工 `TurnBasedSession` 及上下文预填 RPC；未就绪前首期通过 `DualEngineRuntimeRouter` 派发专才或文本摘要 + 首帧 `kind=4` | `F1-4` | 待引擎实现 |
| `FB-05` | 非沙盒公证 DMG 拉起 Helper | `vendor/omni-duplex/macos/Helper/Helper.entitlements` 写死 `app-sandbox` + `inherit`，非沙盒主应用启动会被内核 `EXC_BAD_INSTRUCTION` 拒杀 | 在 `omni-duplex` CMake 打包配置拆分非沙盒 Hardened Runtime Helper signature profile；本仓已通过 `App/MiniCPMHelper.entitlements`、`build-signed-app.sh` 双 Helper 重签及非沙盒 `modelPath` 旁路验证通过 | Spike 1 阻塞项 | 宿主已旁路并通过双 Helper 签名验证（上游待拆分） |
| `FB-07` | 持续倾听旁路抽取、实时字幕与 `I13` 归属 | 引擎不输出用户侧转写（收敛决策 #8「不强制引入用户 ASR」），旁路抽取与归属判断缺少输入 | 先以 `SpeechAnalyzer` 退路测出基线；不达标再评估引擎输出带 `unit_seq` 对齐的用户侧转写（详见 §4.3） | `F1-4`（ASR 模式）/ 收敛决策 #8 | 待基线实测 |
| `FB-08` | 到点提醒、回桌衔接的语音增强 | 宿主经 `kind=4` `user_text` 注入事件后，模型可能不开口；`listen_prob_scale` 只能会话级调整 | 注入单元可携带限时的开口倾向（不强制），并能把后续 `decision` 归因到该注入（详见 §4.3） | `E1` / `listen_prob_scale` | 待评估 |
| `FB-09` | 自动打断后「接着说」 | 打断后只保留按播放比例截断的文本前缀并补轮次结束标记，无从截断处续写的操作 | 新增限时 `continue_reply`：去除合成结束标记并从保留前缀续写，同步更新 `KvInterleave` 形式化模型（详见 §4.3） | `F0-2` / `F1-3` | 待评估 |
| `FB-10` | 持续倾听开启桌前感知 | 视觉降频步长上限 30 单元，滑窗按整轮淘汰不区分画面；全天低频画面会挤占语音上下文并放大 `FB-03` 停顿 | 时间基准的更低频率、画面 token 优先淘汰或上限、按帧 token 成本上报（详见 §4.3） | `F1-1a` / `F1-1b` / `P1-4` / `FB-03` | 待评估 |
| `FB-11` | 话轮边界旁路抽取与 Omni 并发 | `MiniCPM5` 在实时通话进行中抽取会与 `omni-duplex-helper` 争用 GPU；TurnBased 协议无受约束结构化输出 | 专才低优先级/让步模式、GBNF/JSON Schema 约束输出，并完成并发长稳实测（详见 §4.3） | Spike 1 / §3.1 并发 `[待实测]` | 待实测 |
| `FB-12` | 「正在想…」超时与诊断 | `decision` 只有 Listen/Speak 结果，无法区分“接近开口”与“决定不接话” | `decision.metrics` 可选携带开口概率（缺失省略），供超时校准与诊断窗使用（详见 §4.3） | `F0-3` 遥测 | 待评估（低优先） |
| `FB-06` | 自定义参考音色录制/导入任意 WAV | 仅替换裸 WAV 不生成 Token2Wav `PromptBundle`，合成仍退回默认音色声纹；当前提取脚本停留在 Python `pyt2w` | 评估将 CAMPPlus + SpeechTokenizer + Mel 特征提取子图迁移至 C++/GGUF 并入 `od_bundle_set_voice` | `F1-2` 扩展 | 待排期 |

### 4.3 `FB-07`–`FB-12` 详细需求说明（2026-12-12 交互规格调整）

**来源**：`minicpm-design` 本轮交互调整（旁路抽取与卡片先行、`I13` 归属、桌前感知与离开桌前、对话活跃窗口、「正在想…」与「接着说」），对应规格见 [live-session.md](../../minicpm-design/docs/product/live-session.md) 与 [memory-agent-routing.md §0.3](../../minicpm-design/docs/product/memory-agent-routing.md#03-结构化动作的承载旁路异步抽取与卡片先行)。**证据强度**：外部依据来自 2026-12-09 课堂 Demo 录屏分析（仓外资料，云端 `o5` 模型 + 应用侧看门狗，5 段共约 16 分钟），它说明这类机制容易失败，但不代表本机 `MiniCPM-o` 的失败率；下列阈值均为 **[待实测]** 的初始目标，需以本机基线校准。引擎现状均已对照 `vendor/omni-duplex/docs/{helper-protocol,session-protocol,requirements-and-duplex-session,feature-roadmap}.md` 核对。

#### `FB-07` 用户侧实时转写

- **App 需求**：持续倾听期间需要带时间戳的用户侧转写，作为旁路抽取输入、实时字幕和 `I13` 归属依据（麦克风通道的话轮才算用户本人）。设计优先使用引擎自身输出，退路是系统本机转写。
- **引擎现状**：`decision.text` 只含模型回应；收敛决策 #8 明确当前阶段不引入用户 ASR；`F1-4` 规划的同底座 ASR 与 `DuplexSession` 互斥租用，无法在通话中并行。
- **外部证据**：Demo 中实时主模型边说话边写结构化记录，一句话带 3 个目标词时 5 次中有 4 次漏记或错挂；把记录移到转写旁路是本轮设计的前提。
- **可验证标准**（**[待实测]**）：① 一句话结束到定稿转写可用 ≤ 1.5 s；② 中英桌面远场测试集的字错率不劣于 `SpeechAnalyzer` 基线；③ 开启后双工 `decision P95` 仍 ≤ 1 s 节拍，`rtf` 回退 ≤ 5%；④ 纯内存，不写盘。
- **候选方案与裁决顺序**：先在 App 侧以 `SpeechAnalyzer` 流式转写测出质量、延迟与功耗基线（现有 `OfflineSpeechTranscriber` 只做录音后的离线转写，需扩展为按人声活动门控的内存 PCM 流式输入），这一步不需要改引擎；不达标时再评估 (a) 双工模型顺带输出用户转写（需模型侧支持，回流到 §4.1），或 (b) 复用 APM 编码特征的轻量转写头。`F1-4` 的同底座 ASR 因互斥租用不作为通话中方案。
- **协议影响**：若走引擎方案，新增下行事件（如 `user_transcript{generation, unit_seq, epoch, partial|final, text, t0_ms, t1_ms}`），属线协议新增，先发引擎再随 pin bump 改 `OmniDuplexAdapter`。

#### `FB-08` 注入事件的开口倾向与结果可观测

- **App 需求**：到点提醒和回桌衔接由宿主确定性地先出卡片或通知，Omni 语音只是增强（[卡片先行](../../minicpm-design/docs/product/memory-agent-routing.md#03-结构化动作的承载旁路异步抽取与卡片先行)）；宿主注入只请求开口，绝不下达“只调用工具、不要说话”。
- **引擎现状**：可经 `kind=4` 注入 `user_text`；`listen_prob_scale`（`[0, 8]`）是会话级参数，下次启动 LLM 时生效；有 `force_listen`，没有对应的“倾向开口”；`decision` 按单元可观测。
- **外部证据**：Demo V5 中看门狗 5 s 内两次共注入 4 条“静默补卡、不要开口”事件，模型既没补卡也没说话，冷场 8–9 s；另一段同类注入成功，说明遵从是概率性的。
- **诉求**：`kind=4` 单元增加限时开口倾向（如 `flags` 新位或单元级 `listen_prob_scale` 覆盖，在 N 个单元后自动失效，不强制开口、不影响后续单元），`decision` 携带触发它的输入 `id`，宿主可据此判断注入是否被响应。
- **可验证标准**（**[待实测]**）：在固定注入测试集（到点提醒、回桌衔接各 ≥ 50 例）上，3 个单元内开口率显著高于当前基线（目标 ≥ 90%）；非注入单元的 Listen/Speak 分布无显著变化；未知 flag 被拒绝而不是被忽略。
- **App 侧兜底**：无论引擎是否支持，卡片与通知都由宿主保证；本项只提高语音增强的命中率。

#### `FB-09` 误打断后从截断处续写

- **App 需求**：自动打断（笑声、跟读、附和）后，用户在几秒内没有说出实质内容时，「停下回应」原位短时变为「接着说」，点击或说“你继续”即让它接着说，不重复已播内容。
- **引擎现状**：`interrupt` 递增 `epoch`；`ack_playback` 按 `floor(文本 token 数 × played_frames / 已交付帧数)` 保留前缀并补轮次结束标记；没有续写操作。
- **外部证据**：Demo 中跟读打断后字幕停在残句 13 s；笑声重叠后模型僵住，测试者要说“you can finish”才恢复。
- **诉求**：新增 `continue_reply(generation, epoch)`，只在打断后的短窗口内、且其后未接纳含实质语音的输入时可用：撤销合成的轮次结束标记，从保留前缀继续 Speak；超出条件时返回 `rejected`，由 App 恢复「停下回应」。`epoch` 语义不变（续写属于新代次输出）。
- **可验证标准**（**[待实测]**）：续写首音 ≤ 当前 `first_pcm` 基线 + 300 ms；≥ 90% 用例重复已播内容 ≤ 2 个词；`KvInterleave.tla` 增加续写动作后模型检查与变异测试通过；C++ trace 回放覆盖“打断 → 续写 → 再打断”。
- **过渡方案**：引擎未支持前，App 可注入“请接着刚才的话说完”，但这属于 `FB-08` 的注入类，命中率不可靠，仅作临时方案并在 UI 上照常定稿「已打断」。

#### `FB-10` 持续倾听的长时低频视觉输入

- **App 需求**：「持续倾听」开启桌前感知时，画面以低频进入常驻 Omni，可能连续数小时；在场/离开判断与人脸朝向由 App 侧 `Vision` 完成，不依赖引擎。
- **引擎现状**：`VisionPolicy` 的 `throttled` 步长为 `2..30` 单元（最低约每 30 s 一帧），支持 `idle_unload_units`、发声期降频与 4 档压力；滑窗按整轮淘汰、保护 `system_preserve_length`，不区分画面与语音 token；`4096` 窗口约第 290 单元有 `~6.567 s` 重算停顿（`FB-03`）。
- **诉求**：① 支持按时间而非单元计的更低频率（如每 20–60 s 一帧）；② 画面 token 优先淘汰或设置占比上限，避免挤掉近期语音与文字；③ 按帧上报实际 token 成本（缺失省略）；④ VPM 闲置卸载后重载耗时可观测。
- **可验证标准**（**[待实测]**）：每 20 s 一帧、连续 2 小时持续倾听，无 OOM，KV 始终在高低水位内，画面 token 占比不超过配置上限，滑窗停顿不超过 `FB-03` 的裁决目标，`decision P95` ≤ 1 s。
- **依赖**：与 `FB-03` / `P1-4` 的滑窗停顿消减同批推进；在此之前，App 先沿用实时会话视觉节奏与热/电降档阶梯（规格标 `[待定 / 随引擎滑窗能力演进]`）。

#### `FB-11` 旁路抽取专才与常驻 Omni 并发

- **App 需求**：每个话轮边界由 `MiniCPM5` 从用户侧转写中抽取结构化动作（一句话多件事逐条产出），抽取期间语音对话不能卡顿。
- **引擎现状**：`DualEngineRuntimeRouter` 已声明 `supportsCoResidentSpecialists = true`，两个 Helper 独立进程；§3.1 的单进程实测显示 `MiniCPM5` 回合末释放 `1,320 MiB` Metal 驻留，但真实 `MiniCPM-o 4.5` 权重与专才的联合并发长稳压测仍为 **[待实测]**；TurnBased JSON-lines 协议没有受约束结构化输出。
- **诉求**：① TurnBased Helper 提供低优先级或分段让步的解码模式，与双工 Helper 并发时优先保障双工节拍；② 请求可携带 GBNF 或 JSON Schema 约束（`llama.cpp` 已有语法约束采样），输出保证可解析；③ 抽取完成后照常 park 专家内存。
- **可验证标准**（**[待实测]**）：真实 Omni 权重持续倾听中每 10 s 触发一次 ≤ 300 token 的抽取，连续 1 小时：双工 `decision P95` ≤ 1 s、`rtf` < 1、无可闻断音；单次抽取 ≤ 2 s；约束输出 100% 可解析；双 Helper 合计 `phys_footprint` 在 32 GiB 预算内留有余量。
- **协议影响**：TurnBased 协议新增约束字段与优先级字段，先在 `omni-duplex/macos/TurnBasedHelper` 发布，再随 pin bump 更新 `TurnBasedHelperHost.swift`。

#### `FB-12` `decision` 携带开口概率（低优先）

- **App 需求**：「正在想…」只在预期会有回应时显示，超时未开口要静默回到「聆听中」；超时时长需要依据数据校准，诊断时也需要知道模型为何没开口。
- **引擎现状**：`decision` 只有 Listen/Speak 结果与 `listen_prob_scale` 作用后的决策。
- **诉求**：`decision.metrics` 可选携带本单元的开口概率（缺失时省略，不补 `0`）。
- **可验证标准**：字段只在真实计算时出现；开启前后决策分布与 `decision P95` 无变化。App 侧先只用 App VAD 结束点加连续 Listen 单元数实现超时，本项不阻塞。
