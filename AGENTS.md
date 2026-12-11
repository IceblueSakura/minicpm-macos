# Sidelamp macOS (`minicpm-macos`)

macOS 27 standalone desktop implementation (Swift 6 / SwiftUI + AppKit) for **Sidelamp** (`Sidelamp · by OpenBMB`; pure on-device all-day desktop AI companion powered by **OpenBMB** models), locking **Apple Silicon 32 GiB+ UMA** as the v0.5/v1.0 full-experience baseline (avoiding complex 16 GiB degraded choreography in initial releases). Keep existing repository paths (`minicpm-macos`, `../minicpm-design`), Xcode target `MiniCPM`, and DTCG `$extensions.minicpm` stable unless explicitly scheduled for a technical rename.

## Authoritative Sources (Single Source of Truth)

- **Product spec, invariants (`I1–I12`, `L1–L5`), copy, and visual tokens:** `../minicpm-design` (`AGENTS.md` and `docs/{style,product,platforms/macos}/`). Do not duplicate or diverge from product specifications here.
- **Package boundaries, commands, and launch flags:** [README.md](README.md).
- **Implementation reality vs. pending UI stubs, Spike 1–5 plan, and engine feedback:** [docs/integration-and-roadmap.md](docs/integration-and-roadmap.md).

## Engineering Hard Rules

- **Strict macOS-only & dependency layering:** Never add `#if os(iOS)` branches. Keep one-way dependencies across `MiniCPMDesign`, `MiniCPMDuplexCore`, `MiniCPMMacMedia`, `MiniCPMDuplexUI`, and `App/`.
- **Engine isolation:** `App/MiniCPM/Adapter/OmniDuplexAdapter.swift` is the ONLY file allowed to import `OmniSessionHost`. Never leak wire JSON or `OmniSessionHost` types into `MiniCPMDuplexCore` or `MiniCPMDuplexUI`.
- **Media I/O ownership:** Hardware audio capture truth (`L1`), output-route pause (`L3`), AEC, and multi-track recording (`I9` / `I5` bypass) live exclusively in `Packages/MiniCPMMacMedia`. Inference engines stay pure in-memory with zero default disk writes.
- **Generated tokens:** Sync colors via `bash scripts/sync-tokens.sh ../minicpm-design`. Never hand-edit `*.generated.swift` or `Colors.xcassets`.
- **Pure on-device & telemetry honesty:** No remote inference fallback (`I2`), no unconfirmed silent network calls (`I3`), and omit unavailable telemetry fields instead of padding `0`. Keep primary surfaces warm, approachable, and quiet (reducing cold lab feel on the main canvas while still rejecting cartoon pets) with a single SwiftUI rendering layer (`3 surfaces × 4 model accents` orthogonally decoupled from system accent without `AppleAccentColor` probing; minimalist two-column main window with pinned Today/Ambient Stream + Topic Chats and no `.inspector`; default-visible light single-line collapsed specialist dispatch row above replies; independent `⌥⌘P` Diagnostics & Performance window; persistent MenuBarExtra presence indicator + on-demand non-activating Status & Capture HUD capsule with zero composer input/`⌘K`/memory cues/redaction menu; standalone `.windowLevel(.floating)` SwiftUI redaction window retained as secondary utility; global default binding only on `⇧⌘L` with no `⌘I`).
- **Layout sizing:** Never pin container sizes (`.frame(width:)`/`height:` on panels, sheets, popovers, menu panels). Let content drive size: `ControlWidthVStack` + `drivesStackWidth()` for compact floating panels/popovers, `.frame(idealWidth: metrics.dialogIdealWidth)` + `.presentationSizing(.fitted)` for sheets, `metrics.readingMaxWidth` for reading columns, and control-size-driven primitives (`minicpmIconButton()`, pill styles, `StatusDot`) instead of literal glyph frames. Window minimum sizes and intrinsic graphics are the only exceptions.
- **Dual-engine & signing discipline:** Respect upstream split between `omni-duplex` (`7bee433`, `MiniCPM-o`) and `llama.cpp-omni` (`34b4b36`, LES `MiniCPM5` / `V 4.7` / `OCR`) when integrating TurnBased helpers, and remove `com.apple.security.inherit` from non-sandboxed DMG Helpers. Record engine gaps in `docs/integration-and-roadmap.md` before changing `vendor/omni-duplex`.
- **Docs language:** `AGENTS.md` in English; `README.md` and `docs/*.md` in Simplified Chinese with `[待实测]` for hardware-unverified claims.

## Verification

- `swift build --package-path Packages/MiniCPMDesign`
- `swift test --package-path Packages/MiniCPMDuplexCore`
- `swift test --package-path Packages/MiniCPMMacMedia && swift run --package-path Packages/MiniCPMMacMedia mac-media-probe`
- `swift build --package-path Packages/MiniCPMDuplexUI`
- `xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze`
