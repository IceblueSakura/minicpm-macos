# MiniCPM macOS

Standalone macOS 27 desktop personal assistant for MiniCPM (Swift 6 / SwiftUI + AppKit).

- Authoritative product specification, interactive prototype, safety invariants (`I1–I10`, `L1–L5`), and DTCG token source live in the sibling repository `../minicpm-design` (`docs/01-product.md`, `docs/03-state-spec.md`, `docs/05-design-system.md`, `docs/08-client-architecture.md`, `docs/09-live-session.md`).
- Concurrently evolving inference engine and macOS sandboxed Helper live in `vendor/omni-duplex` (the repository's single active Git submodule).

## Architecture & Module Boundaries

Keep strict one-way package dependencies so parallel worktrees and solo maintenance stay friction-free:

1. `Packages/MiniCPMDesign` — macOS-only visual foundation ("纸与器" 6 themes, `Colors.xcassets`, `ThemeEnvironment`, `BrandMark`, `DualTrackWaveformView`, `FontRegistry`). Synced one-way from `minicpm-design` via `bash scripts/sync-tokens.sh ../minicpm-design`. Never edit `*.generated.swift` or `Colors.xcassets` by hand.
2. `Packages/MiniCPMDuplexCore` — pure Swift rules, state machines, `I1–I10` & `L1–L5` invariants, capability intersection (`model ∩ engine ∩ platformVerified`), and engine-agnostic `AssistantRuntime` / `MediaHost` protocols + fakes. Zero SwiftUI, AppKit, AVFoundation, or `OmniSessionHost` imports.
3. `Packages/MiniCPMMacMedia` — macOS hardware media host (`AVAudioEngine` / `VoiceProcessingIO` AEC, CoreAudio `L3` output-route monitoring, `L1` capture truth, `I9` dual-track recording with `I5` physical bypass on temporary chats, and future `ScreenCaptureKit` / camera capture) plus `mac-media-probe` CLI. Depends only on `MiniCPMDuplexCore`.
4. `Packages/MiniCPMDuplexUI` — pure SwiftUI views (Companion HUD, Live Workspace, Dual-track Replay, 4-layer Inspector, Theme Picker, Markdown/Code renderer). Depends only on `MiniCPMDesign` and `MiniCPMDuplexCore`.
5. `App/MiniCPM.xcodeproj` (`App/MiniCPM/`) — thin desktop shell (`Window`, non-activating floating `NSPanel`, `MenuBarExtra`, `Settings`), outermost `OmniDuplexAdapter` (the ONLY file allowed to import `OmniSessionHost`), and sandboxed signing/packaging.

## Hard Rules

- Do NOT introduce `#if os(iOS)` cross-platform branches; iOS is developed independently by another team.
- Do NOT leak `OmniSessionHost` types or wire JSON into `MiniCPMDuplexCore` or `MiniCPMDuplexUI`. Keep engine integration confined to `App/MiniCPM/Adapter/OmniDuplexAdapter.swift`.
- Hardware capture truth (`L1`), audio output-route pause (`L3`), AEC, and dual-track recording (`I9` / `I5` bypass) belong exclusively to `MiniCPMMacMedia`. Local inference engines stay pure in-memory with zero default disk writes.
- Failures never silently switch `RunPlace` (`I2`); missing telemetry fields are omitted rather than fabricated as `0`; live UI entries are gated by `model ∩ engine ∩ platformVerified`.
- Desktop Companion HUD stays non-anthropomorphic, non-activating by default, free of performance numbers, and respects the Full-Screen Space policy (`moveToActiveSpace` when idle; `canJoinAllSpaces` + `fullScreenAuxiliary` when actively capturing or explicitly summoned).

## Verification

- Core invariants: `swift test --package-path Packages/MiniCPMDuplexCore`
- Media & hardware route probe: `swift test --package-path Packages/MiniCPMMacMedia && swift run --package-path Packages/MiniCPMMacMedia mac-media-probe`
- Full app build & static analysis: `xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze`
- Signed sandbox bundle (dual-mode): `OMNI_SIGN_IDENTITY="..." bash scripts/build-signed-app.sh [--helper PATH]`
