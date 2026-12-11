# Sidelamp 工程集成现状、悬空接线对照与反馈闭环

本文是 `minicpm-macos` 仓库唯一的**工程实现状态、两阶段发布战略、双引擎落地决策与技术反哺闭环**权威文档。产品定位、安全不变式（`I1–I12` / `L1–L5`）与视觉/交互定版规范以 [`minicpm-design` 需求核对总表](../../minicpm-design/docs/product/requirements-checklist.md) 为唯一权威，本文不重复定义产品规则。全量功能缺口与按里程碑分层的补全清单见 [功能缺口台账](feature-gaps.md)。

---

## 1. 三仓职责、两阶段发布战略与硬件基准

### 1.1 两阶段社区发布战略与 32 GiB+ 首版门槛
本实现仓承担“从 OpenBMB + Apple 生态优势出发打造社区旗舰代表作，并通过高频真机使用反哺模型与推理层演进”的工程落地，采用**两阶段聚焦发布**与**32 GiB+ 首版完整体验门槛**：

- **硬件基准收口**：首阶段（`v0.5` / `v1.0`）直接锁定 **Apple Silicon 32 GiB+ UMA** 为完整体验前提，先不编写复杂的 16 GiB 多档内存降级编排，把研发精力集中于打穿「Omni 全天候常驻不断线 + `llama.cpp-omni` LES 专才流式并发并在回合末 `park_expert_memory()` 归还物理页」的旗舰体验。
- **阶段一 · `v0.5` 社区技术预览版（快跑反馈飞轮）**：
  1. 置顶「今日伴随流」+ 独立专题对话 + 零落盘临时对话；
  2. 现役 `MiniCPM-o` 实时陪伴（持续倾听 / 静默待命 + 通用按住说话；默认克制观察者 + 背景纯内存不落盘 + 可选 24h 纯文本回顾极客开关）；
  3. 独立 `sidelamp-turnbased-helper` 接入 `llama.cpp-omni` LES 三专才（`MiniCPM-V 4.7` / `MiniCPM-OCR` / `MiniCPM5`）+ 回答上方默认轻盈单行折叠派发行 + 截屏/圈注；
  4. 宿主侧基础混合双轨定时提醒（短时语境提醒 + 基础 Apple Reminders 写入）；
  5. `⌥⌘P` 独立诊断与性能窗 + 脱敏诊断反馈包 + 托管模型下载/导入。
- **阶段二 · `v1.0` 全天候时间感知旗舰版**：
  1. 极低功耗本地「轻量唤醒」门控与完整三档在场平滑切换（含会议软件自动退让与离电/过热平滑降档）；
  2. 接入下一代 **Time-Aware Omni**，落地全部 4 项高阶时间感知闭环（对话式延后/销项与礼貌时机、隐式承诺捕捉、离座回桌衔接、时间锚点回溯与节律感知）；
  3. 完整混合双轨提醒 + Apple Reminders 双向离座兜底；
  4. 落地 **`Sidelamp`** 正式品牌资产、Logo（优先方案 A「现代弧罩微光 × 双轨声息」，留档备选方案 B）与主界面温润视觉微调（圆润波形 `.round` 与时段微标）。
- **次级工具与延伸技能池（不占主线精力）**：独立隐私脱敏浮动窗（保留已有入口作为次级工具）、相册分拣、个人文件夹整理、邮件草稿、系统音共听、本地视频时间戳精看、自定义音色即时克隆、iCloud 加密同步、应用隐私锁。

### 1.2 三仓协作拓扑

```mermaid
flowchart LR
    DESIGN["minicpm-design\n产品规格 · I1–I12 / L1–L5\n1,600 组 OKLCH 门禁 Tokens"] -->|"scripts/sync-tokens.sh\n单向导出 Colors.xcassets"| MAC["minicpm-macos\nSidelamp macOS 27 原生桌面壳\n单一 SwiftUI 渲染 · 双轨实机联调"]
    OMNI["omni-duplex (2073c3b)\n锁定 llama.cpp-omni 7bee433\nMiniCPM-o 全双工与 TLA+ 内核"] == "vendor/omni-duplex\nSubmodule" ==> MAC
    LCPP["tc-mb/llama.cpp-omni (7bee433 · tag b301)\n已内置 LES MiniCPM5 / V 4.7 / OCR"] -.->|"独立 TurnBased Helper 演进"| MAC
    MAC -.->|"真实集成痛点登记至\n第 4 节反馈台账"| OMNI
```

- **单仓唯一边界**：`OmniDuplexAdapter.swift` 是唯一允许 `import OmniSessionHost` 的文件；硬件采集与路由监控归 `MiniCPMMacMedia`；业务状态机与预算估算归 `MiniCPMDuplexCore`；视图骨架归 `MiniCPMDuplexUI`。

---

## 2. 当前工程落地 vs. UI 悬空接线对照表（诚实状态）

> 以下对照如实记录当前代码实现与 `Sidelamp` 定版规格之间的接线状态；按里程碑拆解的完整缺口与待挂载 UI 组件清单见 [功能缺口台账](feature-gaps.md)。

| 能力域 | UI / 状态容器位置 | 当前落地程度 | 说明与后续接入依赖 |
|---|---|---|---|
| **DTCG 3 表面 × 4 强调色 / 字体 / 品牌波形** | `MiniCPMDesign`、`FontRegistry`、`WrappingFlowLayout` | **已真机闭环** | 1,600 组门禁同步就绪；系统与模型强调色正交解耦（零私有键探测）；正文使用 macOS 原生无衬线/衬线/本机字体；空态人设条支持自适应居中折行 |
| **每会话 Workspace / 宏观流图 / 7 秒撤销** | `ConversationPersistenceStore`、`ConversationSidebarView` | **已真机闭环** | 独立目录持久化、多段通话互不覆盖、`I5` 临时旁路、`I9` 7 秒撤销与存储管理已实机验证 |
| **音频 AEC / `L3` 路由暂停 / 双轨录播 / 离线转写** | `MiniCPMMacMedia` | **部分闭环** | `VoiceProcessingIO` 9 声道混缩修复、`L3` 路由与双轨回放已通过测试；真实权重下中文离线 `SpeechAnalyzer` **[待实测]** |
| **`MiniCPM-o` 全双工 `OmniDuplexAdapter`** | `OmniDuplexAdapter.swift` | **接口就绪（非沙盒打包已旁路，真机权重待测）** | 已接入 `E1` 多切片 / `E2` 换音色 / `VisionPolicy`；宿主侧已落地 `MiniCPMHelper.entitlements` + 非沙盒 `modelPath` 加载（`FB-05` 宿主旁路就绪，上游 CMake 拆分待跟进） |
| **非 Omni 多模型库（`MiniCPM5` / `V 4.7` / `OCR` / `SALA`）** | `ModelCatalog`、`ModelSettingsPage`、`⌘K` | **UI 就位（真实 TurnBased Helper 悬空）** | 模型库按实际引擎能力区分可用与暂未开放状态；`MiniCPM-SALA 9B` 标注 `后续版本开放`；真实推理需独立 `sidelamp-turnbased-helper` |
| **单一伴侣双栏主窗 / HUD 骨架** | `ModelReadinessDot`、`LiveConversationTimeline`、`LiveWorkspaceView`、`CompanionHUDView` | **基础骨架就绪（待补齐新定版交互与自动派发）** | 顶栏采用单个 `ModelReadinessDot`（`⌘K` 切模）、实时陪伴态与两行实时控制条骨架已就绪；尚待按新定版补齐置顶「今日伴随流」、默认可见的轻盈单行折叠专才派发行、三档在场切换及按需浮现 HUD；待挂载卡片组件位于 `ReviewCardComponents.swift` |
| **极简双栏主窗 + `⌥⌘P` 诊断与性能窗** | `MacMainWindowView`、`PerformanceMonitorView` | **已真机闭环** | 主窗无右侧 `.inspector`；工具栏与菜单栏统一使用指针负载仪表 `LoadGaugeSymbol`；`⌥⌘P` 导出真实 3 文件脱敏诊断目录（`hardware-signature.json`、`runtime-timings.json`、`engine-counters-sanitized.log`） |
| **独立隐私脱敏浮动窗（次级工具）** | `LocalRedactionView`、`local-redaction` SwiftUI 窗口 | **交互可用（视觉自动识别悬空）** | 独立 SwiftUI `.windowLevel(.floating)` 默认置顶可切换；支持文本正则脱敏 + 内存对照表与图片选取/拖入/`⌘V` 粘贴 + 手动矩形遮罩 + EXIF/GPS 剥离导出；Apple `Vision` 自动识别遮罩待接通 |
| **已实现待挂载组件（圈注 / 共听 / 视频 / 隐私锁）** | `AnnotateSheetView`、`OnboardingAndLockViews`、`ReviewCardComponents` | **代码可编译，按能力接通后挂载** | 圈注画布、应用锁遮罩与 6 类卡片组件保持可编译状态但不挂载到主界面，待后端与采集能力接入后启用（见 [功能缺口台账](feature-gaps.md)） |
| **均衡 8 页原生设置** | `MacSettingsView` 及 7 个子页 | **只保留有实际作用的控件** | 「显示技术信息」默认关闭；登录启动接 `SMAppService`；回答语言偏好写入实时系统提示；系统权限只读查询真实授权；未接通能力统一以「暂未开放」说明；欢迎页链接真实 `AppLinks` 并按引擎能力禁用未接通模型 |

---

## 3. 核查确认的双引擎工程决策与 Spike 1–5 准入路径

经对照 `omni-duplex`（`2073c3b`）与本机 `tc-mb/llama.cpp-omni`（`7bee433` / `tag: b301`）源码实证核实，下一阶段从“UI 悬空接线”推向完整真机运行时前须执行以下 6 项硬决策与 5 个独立探针：

### 6 项底层工程硬决策
1. **非沙盒主应用 Helper Entitlements 拆分**：`Sidelamp` 主发行形态为非 App Sandbox 的 Developer ID 公证 DMG；`vendor/omni-duplex/macos/Helper/Helper.entitlements` 当前包含 `com.apple.security.app-sandbox = true` + `com.apple.security.inherit = true`，非沙盒父进程拉起带 `inherit` 的子进程会被 macOS `secinitd` 瞬间以 `EXC_BAD_INSTRUCTION` 拒杀。本仓已在宿主侧落地非沙盒 Hardened Runtime 旁路（`App/MiniCPM.entitlements` 去沙盒 + `App/MiniCPMHelper.entitlements` 空字典 + `scripts/build-signed-app.sh` 暂存期省略 `-DAPP_HELPER_IDENTIFIER` 并以空字典重签 + `OmniDuplexAdapter` 非沙盒走 `modelPath`），同时保持对上游 `omni-duplex` CMake 打包配置拆分的反馈诉求（见反馈 `FB-05`）。
2. **双独立 Helper 进程隔离**：经源码核实，`omni-duplex` 锁定的 `tc-mb/llama.cpp-omni` `7bee433`（`tag: b301`）**已内置** `MiniCPM-V 4.7`、`MiniCPM-OCR 1.0`（`PROJECTOR_TYPE_MINICPM_OCR_1_0`）与 `MiniCPM5` MoE LES（`llama_moe_experts_geometry_from_file()`、`llama_moe_park_expert_memory()`、`LLAMA_MOE_F_NOCACHE=auto`、`convert_les_gguf.py --thinking keep`），无需另拉分叉仓库即可推进 Spike 1。但因 `omni-duplex` 通过 CMake 源码覆层（`staged-omni-source.cmake`）深度定制全双工管线且后续上游版本仍会独立演进，宿主仍必须维持双独立常驻 Helper（`omni-duplex-helper` 与独立静态链接或私有 rpath 的 `sidelamp-turnbased-helper`）+ 宿主 `I4` 排空仲裁隔离加载、崩溃（`I6`）与 UMA 归因，绝不静态混链或混放冲突 dylib。
3. **LES 原生红利与 `--thinking keep` 模板守卫**：`sidelamp-turnbased-helper` 应直接开启 `LLAMA_MOE_F_NOCACHE=auto`、回合末调用已导出的 C API `llama_moe_park_expert_memory()` 归还物理页，并通过 `llama_moe_experts_geometry_from_file()` 获取真实 UMA 拟合几何；需注意 `7bee433` 中 `llama_moe_slot_runtime::counters_snapshot()` 目前仍为 C++ 内部符号（尚未导出至 `include/llama.h`），在上游补齐 C API 前 LES 命中率/I/O 指标按遥测诚实原则省略、绝不补 `0`。打包/加载 `MiniCPM5` 须统一使用 `--thinking keep`（或由宿主拼接前缀），避免 `convert_les_gguf.py` 默认 `--thinking off` 焊死 `<think>` 切换。
4. **`MiniCPM-OCR 1.0` 与 Apple `Vision` 协同分工**：`MiniCPM-OCR` 为自回归生成式 VLM，不直接产出像素坐标框或传统 OCR 置信度——图像脱敏遮罩先走 Apple `Vision` 零冷启快路径；表格/数值低把握琥珀标黄由 `sidelamp-turnbased-helper` 采样循环记录数字 span 的最小 softmax 概率元数据实现。
5. **自定义参考音色特征提取路线**：`od_bundle_set_voice` 换裸 WAV 不生成 Token2Wav `prompt_cache.gguf` / `PromptBundle`；短期先支持预置音色与离线音色包，任意用户录音即时克隆需迁移特征提取子图至 C++/GGUF（见反馈 `FB-06`）。
6. **全双工三路混音、5 分钟滑窗停顿（`P1-4`）与同模型预填**：开启共听时由 `MiniCPMMacMedia` 并行留存多路原声供 `I9` 落盘，内存混音后送入 `pushUnit`；默认 `4096` 窗口约第 290 单元触发 `~6.567 s` 因果重算停顿及 `F1-4` 前置图文交接策略须通过独立探针压低至流畅体感。

### Spike 1–5 独立可行性探针规划
1. **Spike 1（双 Helper 非沙盒公证 + 32 GiB+ 常驻 Omni × LES 三专才并发压测）**：验证无 `inherit` 的双 Helper 启动与 32 GiB+ 下常驻 Omni 搭配 `F_NOCACHE=auto` / `park_expert_memory()` 的真实 `phys_footprint` 曲线、`--thinking keep` 切换与 `MiniCPM-OCR` 概率阈值校准。
2. **Spike 2（`VoiceProcessingIO` + `Process Taps` 共听与 30s 内存回录）**：实测排除自身 PID 系统音混音、`L3` 切外放瞬停、以及 30 秒 RAM 回录待命功耗与双隐私灯同步（不通过则裁撤可选回录）。
3. **Spike 3（三档在场监听、通用按住说话、分块时序摘要长上下文与 `PruneKv` 停顿消减）**：实测验证「持续倾听（全量进 KV + 分块时序摘要延伸多小时上下文）」「通用按住说话（松开停采灭 `L1` 而模型继续回应）」与低功耗本地「轻量唤醒」门控方案，同步将 KV 滑窗/重算停顿优化至 `< 1.0 s`。
4. **Spike 4（公证 DMG + EventKit 提醒同步 + 桌面系统 API 与 CloudKit 实机验收）**：验证 `EventKit`（Apple Reminders）长期/周期提醒双向同步、会议软件音频检测、全屏 HUD 置顶、`AXUIElement` 安全输入跳过、离线中文 `SpeechAnalyzer`，以及延伸期非沙盒 `embedded.provisionprofile` CloudKit 闭环。
5. **Spike 5（并发状态机 TLA+ 闭环与规格核验）**：对三档在场与分层退让（`presenceMode × L1/L2/L3 × reminders`）、`rollingReplay × LiveSession` (`L1`)、跨会话切模 (`L4 × I4`)、7 秒撤销与异步任务不复活 (`I9 × I5`) 建 TLC 模型并验证闭环。

---

## 4. 需求 → 模型与推理技术反哺矩阵 & `omni-duplex` 反馈台账

### 4.1 产品需求牵引下一代模型与推理层路线图

| 产品场景（本仓实测拉动） | 对下一代模型层的明确需求 | 对推理引擎（`omni-duplex` / `llama.cpp-omni`）与宿主层的明确需求 |
|---|---|---|
| **全天候三档在场 + 持续倾听** | 精准区分“对我说 / 自言自语 / 环境与视频人声”的开口门控；多小时分块时序摘要记忆 | 突破 `omni-duplex` 约 5 分钟（`4096` / 290 单元）滑窗 `~6.567 s` 重算停顿（`FB-03`）；立项验证低功耗本地唤醒门控层（ANE/CPU）与 Omni 毫秒级热切衔接 |
| **混合双轨时间提醒 + 四项高阶时间感知** | 下一代 **Time-Aware Omni**：原生绝对时钟与相对时长感知、隐式承诺提取、口头延后/销项状态追踪、开会/说话间隙礼貌避让 | 宿主侧持久化确定性调度器 + EventKit（Apple Reminders）双向离座同步；锁屏/休眠唤醒时长注入协议；会议软件音频活跃检测 |
| **32 GiB+ 常驻 Omni × LES 专才并发派发** | 高准确率轻量意图路由/专才派发边界判断（何时自答 vs 派 `MiniCPM-V` / `OCR` / `MiniCPM5`）；跨模型 `ContextHandoff` 不失真 | 双 Helper 并发驻留与 `LLAMA_MOE_F_NOCACHE=auto` + `park_expert_memory()` 峰值 UMA 压制，探索长期引擎底层融合以降低双分叉维护成本 |
| **玻璃机箱诊断观测（`⌥⌘P`）** | 暴露真实路由命中、专才耗时与主动开口误触/压制数据 | 真实分项 UMA `phys_footprint`（`FB-02`）、LES Hit/I/O 统计、首音与滑窗耗时采集及一键脱敏反馈包 |

### 4.2 `omni-duplex` 需求反馈台账（Feedback Register）

> 凡拟向 `../omni-duplex` 提出修改的诉求，先在此表登记来自本仓的实测依据与可验证标准，经确认后再跨仓修改。

| 编号 | 来源场景（App 观测） | 具体问题 / 真实诉求 | 对 `omni-duplex` 的拟议调整方向 | 关联既有规划项 | 状态 |
|---|---|---|---|---|---|
| `FB-01` | 实机外放 AEC + 手动/自动打断 | 检验 `VoiceProcessingIO` 外放场景下，本地已入队但未送至声卡的帧是否会被 `ackPlayback` 误判而影响因果裁剪精度 **[待实测]** | 核对 24 kHz 实际硬件播放前沿与 `ackPlayback` 样本差校准边界，必要时微调确认容差或辅助时戳 | `F0-2` / `F0-1`（门 4） | 待实测验证 |
| `FB-02` | `⌥⌘P` 统一内存地图展示 | 验证仅拿到单一 `helper_footprint_bytes` 总数是否足够解释 32 GiB+ 下“LLM / KV / 编码器 / 声码器”各自占比 | 若调优需要分项对比，评估按需接口上报各活跃组件估计或实测常驻字节数（缺失仍省略） | `F0-3` / `P1-1` | 待实测评估 |
| `FB-03` | 多模型切换 + 首音与长会话体感 | 测量 `ModelBundle` 切换与 `first_pcm_s ~1.80 s`、以及 `4096` 窗口约第 290 单元 `~6.567 s` 滑窗停顿的实际影响 | 依据实测裁决优先推进 `P0-1`（流式切片降首音）、`F1-4` 还是 `P1-4`（`PruneKv` 滑窗水位/后台重算） | `P0-1` / `F1-4` / `P1-4` | 待实测裁决 |
| `FB-04` | 同对话先图文铺垫，再切实时通话 | `MiniCPM-o` 需支持先发文字/图片后再将历史原序无损预填进全双工 KV | 补齐 `F1-4` 同权重单工 `TurnBasedSession` 及上下文预填 RPC；未就绪前首期走文本摘要 + 首帧 `kind=4` | `F1-4` | 待引擎实现 |
| `FB-05` | 非沙盒公证 DMG 拉起 Helper | 当前 `Helper.entitlements` 写死 `app-sandbox` + `inherit`，非沙盒主应用启动会被内核 `EXC_BAD_INSTRUCTION` 拒杀 | 在 `omni-duplex` CMake 打包配置拆分非沙盒 Hardened Runtime Helper signature profile（与沙盒 App 商店模式解耦）；本仓已通过 `App/MiniCPMHelper.entitlements`、`build-signed-app.sh` 省略 `-DAPP_HELPER_IDENTIFIER` 重签及 `OmniDuplexAdapter` 非沙盒 `modelPath` 旁路解除阻塞 | Spike 1 阻塞项 | 宿主已旁路（上游待拆分） |
| `FB-06` | 自定义参考音色录制/导入任意 WAV | 仅替换裸 WAV 不生成 Token2Wav `PromptBundle`，合成仍退回默认音色声纹；当前提取脚本停留在 Python `pyt2w` | 评估将 CAMPPlus + SpeechTokenizer + Mel 特征提取子图迁移至 C++/GGUF 并入 `od_bundle_set_voice` | `F1-2` 扩展 | 待排期 |
