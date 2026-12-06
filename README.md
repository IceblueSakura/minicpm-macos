# MiniCPM for macOS

MiniCPM 原生 macOS 27 桌面个人助手（Swift 6 / SwiftUI + AppKit），面向 **16 GiB+ MacBook（以 32 GiB Apple M5 为测试基准）**：采用 **「非抢焦桌面伴侣浮条 (`NSPanel`) + 菜单栏常驻 (`MenuBarExtra`) + 主对话工作窗 (`Window`)」** 三层协同架构，主体保持安静极简，并按需展开两级精密仪器级 `Swift Charts` 性能面板（`⌘I` 检查器 + 规划中 `⌥⌘P` 性能监测窗）。

助手按“专项能力优先”支持 **多模型按需切换**（如纯文本写脚本与长文 `MiniCPM5`、视觉识图与文档 `MiniCPM-V`、全双工实时音视频 `MiniCPM-o`），严格按 **`模型支持 ∩ 引擎实现 ∩ 平台真机验证`** 交集开放入口、绝不静默切换模型或运行位置（`I2` / `L4`）。现阶段专注纯粹本机运行，**暂缓在线 API 接入实现**（仅在核心状态机保留未来备用锚点）。

> 产品规格、交互原型与 DTCG Token 权威源位于 [`minicpm-design`](../minicpm-design/README.md)；底层全双工推理内核与沙盒 Helper 来自 [`omni-duplex`](../omni-duplex/README.md)（已停止脱离 App 的独立并行开发，当前通过 `vendor/omni-duplex` 单一 Git Submodule 锁版接入，后续演进由本仓体验反馈拉动）。接入里程碑与反馈台账见 [接入路线与反馈闭环](docs/integration-and-roadmap.md)。

## 仓内架构与并行开发边界

本仓采用 **1 个外部 Submodule + 4 个仓内 SwiftPM 本地包 + 薄 App 装配层**，日常可通过 `git worktree` 在不同包上并行开发而无 submodule 指针摩擦：

| 路径 | 职责 | 依赖边界 | 验证方式 |
|---|---|---|---|
| `vendor/omni-duplex` | Git Submodule：钉死 `OmniSessionHost` Swift API、`Helper.entitlements` 与 `stage-macos-helper.cmake`（当前锁版 `2073c3b`，已含 `F0-2` / `F0-3` / `F1-1a` / `F1-1b` / `E1` / `E2` 与 `2073c3b` 事件唤醒精简） | 仅由 `App/MiniCPM/Adapter/OmniDuplexAdapter.swift` 引用 | 由本仓使用反馈拉动上游，按里程碑显式 bump SHA |
| `Packages/MiniCPMDesign` | 纯视觉地基：6 套“纸与器”主题 `Colors.xcassets`、`ThemeEnvironment`（含 `minicpmProminentPill`）、`BrandMark`、`DualTrackWaveformView`、`FontRegistry` | 零业务逻辑与引擎依赖；通过 `scripts/sync-tokens.sh` 从 `minicpm-design` 单向同步 | `swift build --package-path Packages/MiniCPMDesign` |
| `Packages/MiniCPMDuplexCore` | 纯 Swift 规则与状态机：`ModelProfile`（多模型分工与 16G/32G 预算）、`I1–I10` / `L1–L5` 不变式、能力交集门控、抽象 `AssistantRuntime` / `MediaHost` 协议与仿真模拟实现 | 零 SwiftUI、零硬件、零 `OmniSessionHost` | `swift test --package-path Packages/MiniCPMDuplexCore` |
| `Packages/MiniCPMMacMedia` | 纯 macOS 硬件媒体宿主：`AVAudioEngine` / `VoiceProcessingIO` AEC、CoreAudio 路由监听（`L3`）、采集真相（`L1`）、普通双轨录播（`I9`）与临时对话物理旁路（`I5`） | 仅依赖 `MiniCPMDuplexCore` | `swift test --package-path Packages/MiniCPMMacMedia` 与 `swift run --package-path Packages/MiniCPMMacMedia mac-media-probe` |
| `Packages/MiniCPMDuplexUI` | 纯 SwiftUI 视图：伴侣浮条 HUD、双轨波形、实时控制条、主窗多模型/文档/回放区、两级精密 `Swift Charts` 性能面板（`⌘I` 检查器 / `⌥⌘P` 性能监测窗）、主题网格、Markdown/代码块渲染 | 仅依赖 `MiniCPMDesign` + `MiniCPMDuplexCore` | `swift build --package-path Packages/MiniCPMDuplexUI` |
| `App/MiniCPM.xcodeproj` | 薄桌面外壳装配：`Window` / 非抢焦 `NSPanel` / `MenuBarExtra` / `Settings`、`OmniDuplexAdapter` 与签名打包 | 顶层唯一集成者 | `xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze` |

## 常用开发命令

```sh
# 1. 运行纯 Swift 核心不变式测试（秒级，不依赖声卡或模型）
swift test --package-path Packages/MiniCPMDuplexCore

# 2. 运行媒体层单元测试与本机音频路由硬件探针
swift test --package-path Packages/MiniCPMMacMedia
swift run --package-path Packages/MiniCPMMacMedia mac-media-probe

# 3. 从 minicpm-design 单向同步已校验的设计 Token
bash scripts/sync-tokens.sh ../minicpm-design

# 4. 命令行编译与静态分析主 App
xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze

# 5. 双模式签名打包（复用已编译的 omni-duplex-helper，或设置 LLAMA_CPP_OMNI_DIR 从 submodule 编译）
OMNI_SIGN_IDENTITY="$OMNI_SIGN_IDENTITY" bash scripts/build-signed-app.sh \
  --helper ../omni-duplex/build/native/omni-duplex-helper
```

## 快捷键与启动参数

- `⇧⌘L`：显示或隐藏非抢焦桌面伴侣浮条（`NSPanel`）
- `⌘I`：展开或收起右侧运行详情微距检查器
- `⌥⌘P`：打开或置前独立性能监测窗（16G/32G 统一内存地图、时序曲线、本机多模型对照）
- `⌘K`：调起快速模型切换面板（`MiniCPM5` / `MiniCPM-V` / `MiniCPM-o` 显式切换与内存预估）
- `⌘,`：打开设置窗口（`190pt` 固定侧栏）
- 启动参数：`-theme <plain|celadon|xuan|indigo|wisteria|lab>`、`-appearance <system|light|dark>`、`-companion <collapsed|expanded>`、`-fake`（强制使用模拟引擎以便脱离真实权重调试界面）
