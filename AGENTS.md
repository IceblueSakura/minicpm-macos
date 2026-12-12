# Sidelamp macOS (`minicpm-macos`)

macOS 27 desktop app (Swift 6 / SwiftUI + AppKit) for **Sidelamp** (`Sidelamp · by OpenBMB`), a pure on-device
all-day desktop AI companion powered by **OpenBMB** models. Apple Silicon with 32 GiB+ UMA is the v0.5/v1.0
full-experience baseline; do not add 16 GiB degraded choreography. Keep the repository paths (`minicpm-macos`,
`../minicpm-design`), the Xcode target `MiniCPM` and DTCG `$extensions.minicpm` stable unless a rename is scheduled.

## Repositories and Sources of Truth

- **Product spec, invariants (`I1–I12`, `L1–L5`), copy, tokens and surface structure:** `../minicpm-design`
  (`AGENTS.md`, `docs/{style,product,platforms/macos}/`). Read the relevant spec before changing a surface; when a UX
  change diverges from it, update the spec first. Do not restate product rules here.
- **Inference engine:** `../omni-duplex`, its own repository with its own `AGENTS.md`. It owns `omni-duplex-helper`
  (MiniCPM-o full duplex), the `OmniSessionHost` Swift host package and the engine pin of `../llama.cpp-omni`
  (read-only upstream). Engine work happens there, never in this repository.
- **This repository:** app shell, SwiftUI surfaces, media I/O, product state machines and engine adapters.
  Package boundaries, commands and launch flags: [README.md](README.md). Implementation status, Spike plan, pinned
  engine revisions and the engine feedback register: [docs/integration-and-roadmap.md](docs/integration-and-roadmap.md).
- **Agent skills** ([Agent Skills](https://agentskills.io/specification) format): `.agents/skills/`; for UI/UX work
  read `.agents/skills/sidelamp-ui-verify/SKILL.md`. `.claude/skills` is only a symlink to it.

## App ↔ Engine Boundary

- **Consumption:** the `vendor/omni-duplex` submodule pins the engine source, and Xcode links only `OmniSessionHost`
  from `vendor/omni-duplex/macos/SessionHost`. Helper executables are built in the engine repository and passed in
  prebuilt: `scripts/build-signed-app.sh --helper … --turnbased-helper …` restages and re-signs them with
  `App/MiniCPMHelper.entitlements`. Do not add engine compilation to the app build; the script's from-source
  fallback (`LLAMA_CPP_OMNI_DIR`) is transitional and goes away with the split.
- **Engine-owned paths here:** `vendor/omni-duplex/**` is never edited in place; only its submodule pointer changes.
  `Helpers/TurnBasedHelper/**` (`sidelamp-turnbased-helper`: MiniCPM5 / MiniCPM-V / OCR on `llama.cpp-omni`) is
  scheduled to move into `omni-duplex`; until then treat it as engine code under the same rules and do not grow it.
- **App-owned contract:** `MiniCPMDuplexCore` defines the engine-agnostic `AssistantRuntime` / `MediaHost` /
  `RuntimeEvent` contract. `App/MiniCPM/Adapter/` translates engines into it: `OmniDuplexAdapter.swift` is the only
  file that imports `OmniSessionHost`, `TurnBasedHelperHost.swift` is the only speaker of the TurnBased JSON-lines
  protocol, and `DualEngineRuntimeRouter` arbitrates both (`I4` drain, `I6` fault isolation, footprint aggregation).
  Wire JSON and engine types never reach `MiniCPMDuplexCore`, `MiniCPMMacMedia` or `MiniCPMDuplexUI`.
- **Changing the engine:** record the app-observed need with evidence and a verifiable criterion in the feedback
  register (`docs/integration-and-roadmap.md` §4.2), implement it in `../omni-duplex`, then land a dedicated pin
  bump here that updates the adapters, the recorded revisions and verification. Wire-protocol changes are breaking:
  ship the engine side first, then the matching adapter change with the pin bump.
- **Signing:** the app is not sandboxed. Helpers run with `App/MiniCPMHelper.entitlements` (no `app-sandbox`, no
  `com.apple.security.inherit`); never ship the engine repo's sandboxed helper entitlements.

## Engineering Rules

- **macOS only:** never add `#if os(iOS)` branches.
- **One-way package layering:** `MiniCPMDesign` and `MiniCPMDuplexCore` depend on nothing in this repo;
  `MiniCPMMacMedia` → Core; `MiniCPMDuplexUI` → Design + Core; `App/` → all packages and the adapters.
- **Media I/O ownership:** hardware capture truth (`L1`), output-route pause (`L3`), AEC and multi-track recording
  (`I9` / `I5` bypass) live only in `Packages/MiniCPMMacMedia`. Engines stay in memory with zero default disk writes.
- **On-device and honest:** no remote inference fallback (`I2`), no unconfirmed network calls (`I3`); omit
  unavailable telemetry fields instead of reporting `0`.
- **Generated tokens:** sync with `bash scripts/sync-tokens.sh ../minicpm-design`; never hand-edit
  `*.generated.swift` or `Colors.xcassets`.
- **Layout sizing:** never pin container sizes (`.frame(width:)` / `height:` on panels, sheets, popovers, menu
  panels); let content drive size: `ControlWidthVStack` + `drivesStackWidth()` for compact floating panels and
  popovers, `.frame(idealWidth: metrics.dialogIdealWidth)` + `.presentationSizing(.fitted)` for sheets,
  `metrics.readingMaxWidth` for reading columns, and control-size-driven primitives (`minicpmIconButton()`, pill
  styles, `StatusDot`) instead of literal glyph frames. Window minimum sizes and intrinsic graphics are the only
  exceptions.
- **Previews:** every new or reworked surface gets `#Preview`s built on the DEBUG harness in
  `Packages/MiniCPMDuplexUI/Sources/MiniCPMDuplexUI/Preview/`; seed state through the store's public API and runtime
  events, never through preview hooks in `MiniCPMDuplexCore`.

## Verification

```sh
swift build --package-path Packages/MiniCPMDesign
swift test  --package-path Packages/MiniCPMDuplexCore
swift test  --package-path Packages/MiniCPMMacMedia && swift run --package-path Packages/MiniCPMMacMedia mac-media-probe
swift test  --package-path Packages/MiniCPMDuplexUI
xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze
```

Model-free checks above need no engine build. Real-model, signed-bundle and hardware claims need the prebuilt
helpers and a device run; mark them `[待实测]` until observed.

## Documentation

`AGENTS.md` and agent skills in English; `README.md` and `docs/*.md` in Simplified Chinese, keeping technical
symbols and paths verbatim and marking hardware-unverified claims `[待实测]`.
