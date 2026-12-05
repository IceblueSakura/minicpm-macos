# MiniCPM macOS

Standalone macOS 27 desktop personal assistant for MiniCPM (Swift 6 / SwiftUI + AppKit), targeting **16 GiB+ MacBooks (with 32 GiB Apple M5 as the reference benchmark)**.

- Authoritative product specification, interactive prototype, safety invariants (`I1–I10`, `L1–L5`), Quiet Instrument UI/UX references, and DTCG token source live in `../minicpm-design` (`docs/01-product.md`, `docs/02-structure.md`, `docs/03-state-spec.md`, `docs/05-design-system.md`, `docs/08-client-architecture.md`, `docs/09-live-session.md`).
- Full-duplex inference engine and macOS sandboxed Helper live in `vendor/omni-duplex` (the repository's single active Git submodule). **Standalone parallel engine development in `../omni-duplex` has stopped at `1a2346e`**: this app now drives requirement discovery and feeds concrete engine/protocol adjustments back through `docs/integration-and-roadmap.md`.
- Specialized multi-model positioning: support explicit on-demand switching across MiniCPM families (`MiniCPM5` for text/scripting/long-context, `MiniCPM-V` for vision/OCR/docs, `MiniCPM-o` for full-duplex live audio/vision) with **online APIs strictly deferred** as future fallback (`RunPlace` / `I2` guardrails kept only in core state).

## Architecture & Module Boundaries

Keep strict one-way package dependencies so parallel worktrees and solo maintenance stay friction-free:

1. `Packages/MiniCPMDesign` — macOS-only visual foundation ("纸与器" 6 themes, `Colors.xcassets`, `ThemeEnvironment`, `BrandMark`, `DualTrackWaveformView`, `FontRegistry`). Synced one-way from `minicpm-design` via `bash scripts/sync-tokens.sh ../minicpm-design`. Never edit `*.generated.swift` or `Colors.xcassets` by hand.
2. `Packages/MiniCPMDuplexCore` — pure Swift rules, state machines, `I1–I10` & `L1–L5` invariants, capability intersection (`model ∩ engine ∩ platformVerified`), multi-model `ModelProfile` & 16 GiB/32 GiB memory budgeting, and engine-agnostic `AssistantRuntime` / `MediaHost` protocols + simulation/fakes. Zero SwiftUI, AppKit, AVFoundation, or `OmniSessionHost` imports.
3. `Packages/MiniCPMMacMedia` — macOS hardware media host (`AVAudioEngine` / `VoiceProcessingIO` AEC, CoreAudio `L3` output-route monitoring, `L1` capture truth, `I9` dual-track recording with `I5` physical bypass on temporary chats, and future `ScreenCaptureKit` / camera capture) plus `mac-media-probe` CLI. Depends only on `MiniCPMDuplexCore`.
4. `Packages/MiniCPMDuplexUI` — pure SwiftUI views (Companion HUD, Live Workspace, Dual-track Replay, Quiet Instrument `Swift Charts` `⌘I` Inspector & planned `⌥⌘P` Performance Monitor, `⌘K` Model Switcher, Theme Picker, Markdown/Code renderer). Depends only on `MiniCPMDesign` and `MiniCPMDuplexCore`.
5. `App/MiniCPM.xcodeproj` (`App/MiniCPM/`) — thin desktop shell (`Window`, non-activating floating `NSPanel`, `MenuBarExtra`, `Settings`), outermost `OmniDuplexAdapter` (the ONLY file allowed to import `OmniSessionHost`), and sandboxed signing/packaging.

## Hard Rules

- Do NOT introduce `#if os(iOS)` cross-platform branches; iOS is developed independently by another team.
- Do NOT leak `OmniSessionHost` types or wire JSON into `MiniCPMDuplexCore` or `MiniCPMDuplexUI`. Keep engine integration confined to `App/MiniCPM/Adapter/OmniDuplexAdapter.swift`.
- Hardware capture truth (`L1`), audio output-route pause (`L3`), AEC, and dual-track recording (`I9` / `I5` bypass) belong exclusively to `MiniCPMMacMedia`. Local inference engines stay pure in-memory with zero default disk writes.
- Never silently switch models or `RunPlace` (`I2` / `L4`). Mid-thread model switching must preserve conversation history and unsent drafts/attachments, and drain active compute (`I4`) before swapping on 16 GiB baseline slots; unsupported-modality actions prompt in place rather than failing silently or auto-switching. Do NOT add online API key forms or networking code right now (API stays strictly deferred).
- Follow **Quiet Instrument Precision** across telemetry panels (`⌘I` Inspector & `⌥⌘P` Performance Monitor): keep the primary workspace calm, reuse the 6 "纸与器" themes (no neon cyberpunk palettes, no card-itis), render native `Swift Charts` with tabular monospace numbers, and omit unavailable telemetry fields instead of fabricating `0`.
- Failures never silently switch `RunPlace` (`I2`); missing telemetry fields are omitted rather than fabricated as `0`; live UI entries are gated by `model ∩ engine ∩ platformVerified`.
- Desktop Companion HUD stays non-anthropomorphic, non-activating by default, free of performance numbers, and respects the Full-Screen Space policy (`moveToActiveSpace` when idle; `canJoinAllSpaces` + `fullScreenAuxiliary` when actively capturing or explicitly summoned).
- Keep shortcuts consistent: `⇧⌘L` Companion HUD, `⌘I` Inspector, `⌥⌘P` Performance Monitor (planned), `⌘K` Quick Model Switcher (planned), `⌘,` Settings.
- Record concrete engine/protocol gaps or optimization triggers discovered during real macOS testing in `docs/integration-and-roadmap.md` before changing `vendor/omni-duplex`. Documentation rule: `AGENTS.md` in English; `README.md` and `docs/*.md` in Simplified Chinese with `[待实测]` for unverified hardware behavior.

## Verification

- Core invariants: `swift test --package-path Packages/MiniCPMDuplexCore`
- Media & hardware route probe: `swift test --package-path Packages/MiniCPMMacMedia && swift run --package-path Packages/MiniCPMMacMedia mac-media-probe`
- Full app build & static analysis: `xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze`
- Signed sandbox bundle (dual-mode): `OMNI_SIGN_IDENTITY="..." bash scripts/build-signed-app.sh [--helper PATH]`
