# Sideband 工程集成现状、悬空接线对照与反馈闭环

本文是 `minicpm-macos` 仓库唯一的**工程实现状态、前后端悬空接线台账、双引擎落地决策与 `omni-duplex` 需求反馈闭环**权威文档。产品定位、安全不变式（`I1–I12` / `L1–L5`）与视觉/交互定版规范以 [`minicpm-design` 需求核对总表](../../minicpm-design/docs/product/requirements-checklist.md) 为唯一权威，本文不重复定义产品规则。

---

## 1. 三仓职责与协作拓扑

```mermaid
flowchart LR
    DESIGN["minicpm-design\n产品规格 · I1–I12 / L1–L5\n1,600 组 OKLCH 门禁 Tokens"] -->|"scripts/sync-tokens.sh\n单向导出 Colors.xcassets"| MAC["minicpm-macos\nSideband macOS 27 原生桌面壳\n单一 SwiftUI 渲染 · 双轨实机联调"]
    OMNI["omni-duplex (2073c3b)\n锁定 llama.cpp-omni 7bee433\nMiniCPM-o 全双工与 TLA+ 内核"] == "vendor/omni-duplex\nSubmodule" ==> MAC
    LCPP["tc-mb/llama.cpp-omni (34b4b36)\nLES MiniCPM5 / V 4.7 / OCR"] -.->|"独立 TurnBased Helper 演进"| MAC
    MAC -.->|"真实集成痛点登记至\n第 4 节反馈台账"| OMNI
```

- **单仓唯一边界**：`OmniDuplexAdapter.swift` 是唯一允许 `import OmniSessionHost` 的文件；硬件采集与路由监控归 `MiniCPMMacMedia`；业务状态机与预算估算归 `MiniCPMDuplexCore`；视图骨架归 `MiniCPMDuplexUI`。

---

## 2. 当前工程落地 vs. UI 悬空接线对照表（诚实状态）

为使后续引擎与系统权限开发直接对接一份完整、无内部矛盾的桌面界面，主 App 界面已按定版 **Sideband** 五类表面与均衡 8 页设置先期完成装配，各能力当前真实接线状态如下：

| 能力域 | UI / 状态容器位置 | 当前落地程度 | 说明与后续接入依赖 |
|---|---|---|---|
| **DTCG 3 表面 × 4 强调色 / 字体 / 品牌波形** | `MiniCPMDesign`、`FontRegistry` | **已真机闭环** | 1,600 组门禁同步就绪；系统与模型强调色正交解耦（零私有键探测）；正文使用 macOS 原生无衬线/衬线/本机字体 |
| **每会话 Workspace / 宏观流图 / 7 秒撤销** | `ConversationPersistenceStore`、`ConversationSidebarView` | **已真机闭环** | 独立目录持久化、多段通话互不覆盖、`I5` 临时旁路、`I9` 7 秒撤销与存储管理已实机验证 |
| **音频 AEC / `L3` 路由暂停 / 双轨录播 / 离线转写** | `MiniCPMMacMedia` | **部分闭环** | `VoiceProcessingIO` 9 声道混缩修复、`L3` 路由与双轨回放已通过测试；真实权重下中文离线 `SpeechAnalyzer` **[待实测]** |
| **`MiniCPM-o` 全双工 `OmniDuplexAdapter`** | `OmniDuplexAdapter.swift` | **接口就绪（真机权重待测）** | 已接入 `E1` 多切片 / `E2` 换音色 / `VisionPolicy`；打包沙盒 `inherit` entitlement 冲突待按 Spike 1 拆分 |
| **非 Omni 多模型库（`MiniCPM5` / `V 4.7` / `OCR` / `SALA`）** | `ModelCatalog`、`ModelSettingsPage`、`⌘K` | **UI + `SimulationRuntime` 就位（真实 TurnBased Helper 悬空）** | 界面完整呈现四角色与 UMA 四档拟合；`MiniCPM-SALA 9B` 标注 `待引擎支持后开放`；真实推理需独立 `sideband-turnbased-helper` |
| **单一助理自动派发专才（类 subagent）与弱化手动切模** | `ModelReadinessDot`、`ActionTraceGroupView`、`LiveConversationTimeline` | **界面呈现就位（真实派发悬空）** | 工具栏模型胶囊改为单个就绪状态点（悬停说明、点击或菜单「显示 → 选择模型…」`⌘K`）；参与模型写入折叠步骤行（如「已请 MiniCPM-V 4.7 看图」，目前仅演示卡片）；回答旁模型名仅在「显示技术信息」开启时显示；「换用其他模型重新生成」收进回答「更多」菜单；逐条消息操作在最新一问一答常显、其余悬停显现；实时控制条收为两行（倾听方式进「更多」，打字补充按需展开，「停下回应」仅说话时可用）；实时通话本段尚无转写时主区呈现陪伴态（大号双轨波形 + 白话状态 + 一行提示，静音/暂停时半透明基线，控制条此时不重复画波形）；每次新通话都从麦克风开启开始；流图默认只按对话阶段呈现，模型徽章与交接节点仅技术模式；侧栏底部就绪行只在需要注意时出现；输入框语音听写接通前主钮为弱化 `↑`，「深度思考」为本对话开关；真实派发与冷启准备进度需 `sideband-turnbased-helper` 与路由实现后接入 |
| **极简主窗（去检查器）+ `⌥⌘P` 诊断与性能窗** | `MacMainWindowView`、`PerformanceMonitorView` | **已收敛完成** | 已移除右侧 `.inspector` 与 `⌘I`；瀑布条、KV 分配与「导出脱敏诊断包…」均统一收口至 `⌥⌘P` 独立窗口；工具栏「诊断与性能」按钮图标即 SF Symbols 指针负载仪表（分档指针 + 琥珀/朱砂着色，无数字），输入区负载细线与其设置开关已移除；实时通道胶囊改为朱砂点 + 通道 SF Symbols（麦克风/摄像头/屏幕录制 `record.circle`） |
| **精简状态与捕获 HUD（`⇧⌘L`）** | `CompanionHUDView`、`MacCompanionPanelController` | **已收敛完成** | 零输入框、零切模、零内存提醒与零脱敏入口；收起态点击胶囊本体展开；按键倾听模式下以「按住倾听」替代「先听我说 / 静音」；桌面捕获只留「附画面」（原「圈注」「识字」与其为同一动作，已移除，待各自接通后再加回）；捕获结果直接交付主窗当前对话草稿（实时态直接融入原通话） |
| **独立隐私脱敏浮动窗** | `LocalRedactionView`、`local-redaction` SwiftUI 窗口 | **交互可用（规则真实 + 视觉遮罩/EXIF 悬空）** | 独立 SwiftUI `.windowLevel(.floating)` 默认置顶可切换（不关联会话与 HUD）；文本正则脱敏与内存还原对照表可用（关闭/息屏即清）；图片 Apple `Vision` / `ImageIO` 原生管线 **[待实测]** 接入 |
| **极简圈注 / 本地视频时间戳 / 共听系统音 / 短时回录** | `AnnotateSheetView`、`LiveWorkspaceView`、`LiveControlsBar` | **仅演示模式可见（媒体采集悬空）** | 圈注画布未把标注合成到真实画面、视频只记文件名、看屏取景条与系统音共听均无真实采集，因此只在 `-sim` 演示中出现；系统音共听菜单已从控制条移除（曾在无采集时点亮 `L1` 朱砂胶囊）。接通 `AVFoundation` 抽帧、Process Taps 与圈注合成后再放回主界面 **[待实测]** |
| **均衡 8 页原生设置** | `MacSettingsView` 及 7 个子页 | **只保留有实际作用的控件** | 「显示技术信息」默认关闭（恢复默认也保持关闭）；登录启动接 `SMAppService`；回答语言偏好写入实时系统提示；系统权限只读查询真实授权。未接通能力不再摆禁用但看似开启的控件：应用隐私锁、访问与联网记录、隐私窗口自动遮蔽、分轨录音、自动清理与 Spotlight、个人偏好记忆、iCloud、导入导出均以一行「暂未开放」说明。已移除只持久化、不生效的控件（待对应能力实现后按规格加回）：界面语言、附现场捕获快捷键、系统快捷服务、预置参考音色、打断方式、默认收听来源、主动提醒冷却、闲置自动释放内存（及菜单栏对应文案）、省电档、导入方式、调度模式 |

---

## 3. 核查确认的双引擎工程决策与 Spike 1–5 准入路径

经对照 `omni-duplex`（`2073c3b`）与 `tc-mb/llama.cpp-omni`（`34b4b36`）源码实证核实，下一阶段从“UI 悬空接线”推向完整真机运行时前须执行以下 6 项硬决策与 5 个独立探针：

### 6 项底层工程硬决策
1. **非沙盒主应用 Helper Entitlements 拆分**：`Sideband` 主发行形态为非 App Sandbox 的 Developer ID 公证 DMG；`vendor/omni-duplex/macos/Helper/Helper.entitlements` 当前包含 `com.apple.security.app-sandbox = true` + `com.apple.security.inherit = true`，非沙盒父进程拉起带 `inherit` 的子进程会被 macOS `secinitd` 瞬间以 `EXC_BAD_INSTRUCTION` 拒杀。面向 DMG 分发时须拆分为非沙盒 Hardened Runtime profile（见反馈 `FB-05`）。
2. **双独立 Helper 进程隔离**：`omni-duplex` 强制钉死上游 `7bee433`，而 `MiniCPM5` LES、`MiniCPM-V 4.7`、`MiniCPM-OCR 1.0` 位于 `tc-mb/llama.cpp-omni` `34b4b36`。两版 `libllama` / `libggml` C++ 符号已分叉，宿主必须以双独立常驻 Helper（`omni-duplex-helper` 与 `sideband-turnbased-helper`）+ 宿主 `I4` 排空仲裁隔离加载与崩溃（`I6`），绝不静态混链。
3. **LES 原生红利与 `--thinking keep` 模板守卫**：`sideband-turnbased-helper` 应直接开启 `LLAMA_MOE_F_NOCACHE=auto`、回合末调用 `park_expert_memory()` 归还物理页，并通过 `llama_moe_experts_geometry_from_file()` / `counters_snapshot()` 获取真实 UMA 拟合与 LES 统计；打包/加载 `MiniCPM5` 须统一使用 `--thinking keep`（或由宿主拼接前缀），避免 `convert_les_gguf.py` 默认 `--thinking off` 焊死 `<think>` 切换。
4. **`MiniCPM-OCR 1.0` 与 Apple `Vision` 协同分工**：`MiniCPM-OCR` 为自回归生成式 VLM，不直接产出像素坐标框或传统 OCR 置信度——图像脱敏遮罩先走 Apple `Vision` 零冷启快路径；表格/数值低把握琥珀标黄由 `sideband-turnbased-helper` 采样循环记录数字 span 的最小 softmax 概率元数据实现。
5. **自定义参考音色特征提取路线**：`od_bundle_set_voice` 换裸 WAV 不生成 Token2Wav `prompt_cache.gguf` / `PromptBundle`；短期先支持预置音色与离线音色包，任意用户录音即时克隆需迁移特征提取子图至 C++/GGUF（见反馈 `FB-06`）。
6. **全双工三路混音、5 分钟滑窗停顿（`P1-4`）与同模型预填**：开启共听时由 `MiniCPMMacMedia` 并行留存多路原声供 `I9` 落盘，内存混音后送入 `pushUnit`；默认 `4096` 窗口约第 290 单元触发 `~6.567 s` 因果重算停顿及 `F1-4` 前置图文交接策略须通过独立探针压低至流畅体感。

### Spike 1–5 独立可行性探针规划
1. **Spike 1（双 Helper 非沙盒公证 + LES 三专才 16 GB 压测）**：验证无 `inherit` 的双 Helper 启动与 `F_NOCACHE=auto` / `park_expert_memory()` `phys_footprint` 曲线、`--thinking keep` 切换与 `MiniCPM-OCR` 概率阈值校准。
2. **Spike 2（`VoiceProcessingIO` + `Process Taps` 共听与 30s 内存回录）**：实测排除自身 PID 系统音混音、`L3` 切外放瞬停、以及 30 秒 RAM 回录待命功耗与双隐私灯同步（不通过则裁撤可选回录）。
3. **Spike 3（Omni 两种倾听模式、自由对话分块时序摘要长上下文与 `PruneKv` 停顿消减）**：实测验证「按键倾听（未按键不送麦流、模型仍可发声、`L1` 准确灭灯）」与「自由对话（全量进 KV + 按时间块生成时序摘要作为历史上下文，不再做 VAD 静音门控）」，同步优化 KV 滑窗/重算停顿至 `< 1.0 s`。
4. **Spike 4（公证 DMG + CloudKit + 桌面系统 API 实机验收）**：验证非沙盒 `embedded.provisionprofile` CloudKit `encryptedValues` 同步/删云、全屏 HUD 置顶、`AXUIElement` 安全输入跳过、`NSServices` 右键轻浮窗 `Vision` 脱敏与离线中文 `SpeechAnalyzer`。
5. **Spike 5（并发状态机 TLA+ 闭环与设计冻结）**：对 `rollingReplay × LiveSession` (`L1`)、跨会话挂起切模 (`L4 × I4`)、7 秒撤销与异步任务不复活 (`I9 × I5`) 建 TLC 模型并回写冻结 `minicpm-design`。

---

## 4. `omni-duplex` 需求反馈台账（Feedback Register）

> 凡拟向 `../omni-duplex` 提出修改的诉求，先在此表登记来自本仓的实测依据与可验证标准，经确认后再跨仓修改。

| 编号 | 来源场景（App 观测） | 具体问题 / 真实诉求 | 对 `omni-duplex` 的拟议调整方向 | 关联既有规划项 | 状态 |
|---|---|---|---|---|---|
| `FB-01` | 实机外放 AEC + 手动/自动打断 | 检验 `VoiceProcessingIO` 外放场景下，本地已入队但未送至声卡的帧是否会被 `ackPlayback` 误判而影响因果裁剪精度 **[待实测]** | 核对 24 kHz 实际硬件播放前沿与 `ackPlayback` 样本差校准边界，必要时微调确认容差或辅助时戳 | `F0-2` / `F0-1`（门 4） | 待实测验证 |
| `FB-02` | `⌥⌘P` 统一内存地图展示 | 验证仅拿到单一 `helper_footprint_bytes` 总数是否足够解释 16G/32G 下“LLM / KV / 编码器 / 声码器”各自占比 | 若调优需要分项对比，评估按需接口上报各活跃组件估计或实测常驻字节数（缺失仍省略） | `F0-3` / `P1-1` | 待实测评估 |
| `FB-03` | 多模型切换 + 首音与长会话体感 | 测量 `ModelBundle` 切换与 `first_pcm_s ~1.80 s`、以及 `4096` 窗口约第 290 单元 `~6.567 s` 滑窗停顿的实际影响 | 依据实测裁决优先推进 `P0-1`（流式切片降首音）、`F1-4` 还是 `P1-4`（`PruneKv` 滑窗水位/后台重算） | `P0-1` / `F1-4` / `P1-4` | 待实测裁决 |
| `FB-04` | 同对话先图文铺垫，再切实时通话 | `MiniCPM-o` 需支持先发文字/图片后再将历史原序无损预填进全双工 KV | 补齐 `F1-4` 同权重单工 `TurnBasedSession` 及上下文预填 RPC；未就绪前首期走文本摘要 + 首帧 `kind=4` | `F1-4` | 待引擎实现 |
| `FB-05` | 非沙盒公证 DMG 拉起 Helper | 当前 `Helper.entitlements` 写死 `app-sandbox` + `inherit`，非沙盒主应用启动会被内核 `EXC_BAD_INSTRUCTION` 拒杀 | 在 `omni-duplex` CMake 打包配置拆分非沙盒 Hardened Runtime Helper signature profile（与沙盒 App 商店模式解耦） | Spike 1 阻塞项 | 待修改 |
| `FB-06` | 自定义参考音色录制/导入任意 WAV | 仅替换裸 WAV 不生成 Token2Wav `PromptBundle`，合成仍退回默认音色声纹；当前提取脚本停留在 Python `pyt2w` | 评估将 CAMPPlus + SpeechTokenizer + Mel 特征提取子图迁移至 C++/GGUF 并入 `od_bundle_set_voice` | `F1-2` 扩展 | 待排期 |
