# Sidelamp (`minicpm-macos`)

**Sidelamp**（`Sidelamp · by OpenBMB`，由 **OpenBMB** 端侧模型生态驱动的纯端侧全天候书桌 AI 伴侣）的 macOS 27 原生桌面端实现（Swift 6 / SwiftUI + AppKit），首阶段直接锁定 **Apple Silicon 32 GiB+ UMA** 为完整体验门槛（聚焦全天候陪伴 + 时间感知提醒 + 常驻 Omni 派发 LES 专才并发体验，暂不为 16 GiB 编写复杂分档降级编排）。

- **产品定位、交互规范与 DTCG 权威源**：[`../minicpm-design/README.md`](../minicpm-design/README.md)（全仓唯一产品事实源，不在本仓重复抄写产品规则与不变式条文）；
- **全双工多模态引擎内核**：[`../omni-duplex/README.md`](../omni-duplex/README.md)（通过 `vendor/omni-duplex` Submodule 锁版接入）；
- **工程实现现状、v0.5→v1.0 两阶段路线、需求反哺技术矩阵与引擎反馈台账**：[集成路线、实现现状与反馈闭环](docs/integration-and-roadmap.md)。
- **功能缺口与按里程碑分层的补全清单**：[功能缺口台账](docs/feature-gaps.md)。

---

## 仓内模块架构与单向依赖边界

本仓采用 **1 个 Submodule + 4 个本地 SwiftPM 包 + 薄 App 外壳**：

| 路径 | 职责 | 依赖边界 | 验证方式 |
|---|---|---|---|
| `vendor/omni-duplex` | Git Submodule：钉死 `OmniSessionHost` Swift API、`Helper.entitlements` 与 `stage-macos-helper.cmake` | 仅由 [OmniDuplexAdapter.swift](App/MiniCPM/Adapter/OmniDuplexAdapter.swift) 引用 | 由本仓使用反馈按里程碑显式 bump SHA |
| `Packages/MiniCPMDesign` | 纯视觉地基：`3 档表面 × 4 档模型强调色` `Colors.xcassets`、`ThemeEnvironment`、`BrandMark`、`DualTrackWaveformView`、`FontRegistry` | 零业务与引擎依赖；由 `scripts/sync-tokens.sh` 单向同步 | `swift build --package-path Packages/MiniCPMDesign` |
| `Packages/MiniCPMDuplexCore` | 纯 Swift 规则与状态机：`ModelCatalog`、`I1–I13`/`L1–L5` 状态与预算估算、`AssistantRuntime` / `MediaHost` 协议与 `DuplexSessionStore` | 零 SwiftUI、零硬件、零 `OmniSessionHost`（测试替身仅位于 `Tests/`） | `swift test --package-path Packages/MiniCPMDuplexCore` |
| `Packages/MiniCPMMacMedia` | 纯 macOS 硬件媒体宿主：`AVAudioEngine` / `VoiceProcessingIO` AEC、CoreAudio 路由（`L3`）、采集真相（`L1`）、纯内存摄像头桌前感知（`AVCaptureSession` + `Vision`）、双轨录播（`I9`/`I5` 旁路）、离线 `SpeechAnalyzer` | 仅依赖 `MiniCPMDuplexCore` | `swift test --package-path Packages/MiniCPMMacMedia` 与 `mac-media-probe` |
| `Packages/MiniCPMDuplexUI` | 单一 SwiftUI 视图层：精简状态与捕获 HUD、独立隐私脱敏视图、极简圈注、极简双栏主窗流与控制条、统一 `⌥⌘P` 诊断与性能窗、就绪状态点与低显著度 `⌘K` 模型面板、Markdown 渲染 | 仅依赖 `MiniCPMDesign` + `MiniCPMDuplexCore` | `swift build --package-path Packages/MiniCPMDuplexUI` |
| `App/MiniCPM.xcodeproj` | 薄桌面外壳装配：主窗、`local-redaction` 独立 SwiftUI 浮动脱敏窗（`.windowLevel(.floating)`）、`performance-monitor`（`⌥⌘P`）、非抢焦 HUD `NSPanel`、`MenuBarExtra`、均衡 8 页 `Settings` 与打包 | 顶层唯一集成者 | `xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze` |

---

## 常用开发与演示命令

```sh
# 1. 运行纯 Swift 核心不变式测试
swift test --package-path Packages/MiniCPMDuplexCore

# 2. 运行媒体层单测与本机音频路由硬件探针
swift test --package-path Packages/MiniCPMMacMedia
swift run --package-path Packages/MiniCPMMacMedia mac-media-probe

# 3. 从 minicpm-design 单向同步已校验的设计 Token（需先过 1,600 组门禁）
bash scripts/sync-tokens.sh ../minicpm-design

# 4. 命令行构建与静态分析主 App
xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze

# 5. 构建并运行真实 Debug App（支持纯界面调试参数）
#    -surface <id> · -accent-color <id> · -appearance <system|light|dark> · -app-language <system|zh-Hans|en> · -companion <collapsed|expanded> · -perf · -onboarding
open ~/Library/Developer/Xcode/DerivedData/MiniCPM-*/Build/Products/Debug/MiniCPM.app --args -appearance dark

# 6. UI 包测试（含 Preview 场景 fixture 断言）
swift test --package-path Packages/MiniCPMDuplexUI
```

**SwiftUI Preview**：`MiniCPMDuplexUI/Preview/PreviewSupport.swift`（仅 `DEBUG`）提供 `PreviewStage`（脚本化 `PreviewRuntime` 经真实 `RuntimeEvent` 驱动 `DuplexSessionStore`，纯内存零落盘）、`PreviewScenario`（`noModel` / `ready` / `conversation` / `generating` / `live` / `ambientConversation` / `deskAway` / `dueReminder`）、`PreviewThemeMatrix`（3 表面 × 4 强调色）与主窗双栏替身 `PreviewMainWindow`；各主要视图文件末尾附 `#Preview`。UI 迭代与验证流程见 `.agents/skills/sidelamp-ui-verify/SKILL.md`（[Agent Skills](https://agentskills.io/specification) 标准格式，任意支持该规范的 agent 可直接发现；`.claude/skills` 为指向它的软链接）。
