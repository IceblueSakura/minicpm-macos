---
name: sidelamp-ui-verify
description: Iterate on and verify Sidelamp macOS UI/UX changes — render SwiftUI previews of seeded product states, build and launch the real Debug app with theme/state flags, and check windows with cua-driver against ../minicpm-design specs. Use when changing, reviewing, screenshotting or verifying any view in MiniCPMDuplexUI, MiniCPMDesign or App/.
---

# Sidelamp UI iteration & verification

Spec source of truth: `../minicpm-design` (`docs/style/`, `docs/platforms/macos/`). Check copy, tokens and
interaction rules there before judging a screen. Layout rules (no pinned container sizes, etc.) live in `AGENTS.md`.

## 1. Fast loop — Xcode Previews (default)

Preview harness: `Packages/MiniCPMDuplexUI/Sources/MiniCPMDuplexUI/Preview/PreviewSupport.swift` (DEBUG only).

- `PreviewStage(scenario, surface:, accent:, appearance:) { store in … }` — real `DuplexSessionStore` driven by a
  scripted `PreviewRuntime` through real `RuntimeEvent`s; in-memory only.
- Scenarios (`PreviewScenario`): `noModel`, `ready` (first launch: empty Today, no topics), `conversation` (Today
  history + 2 topic chats + inline reminder), `generating` (topic reply streaming), `live` (focused voice session).
- `PreviewThemeMatrix(.light | .dark) { … }` — 3 surfaces × 4 accents grid for small components.
- `PreviewMainWindow(store:)` — preview stand-in for the App's `MacMainWindowView` (same split + principal item).
  Keep it structurally in sync when the real main window layout changes.
- Existing `#Preview`s sit at the bottom of: `LiveWorkspaceView`, `ConversationSidebarView`, `CompanionHUDView`,
  `ModelSwitcherView`, `OnboardingAndLockViews`, `LocalRedactionView`, `PerformanceMonitorView`, `ThemeSwatchGrid`,
  `MarkdownView`. Wrap new previews in `#if DEBUG` (the harness does not exist in Release).
- New state needed? Extend `PreviewScenario` + `PreviewFixtures` via the store's public API / runtime events (never
  by adding preview hooks to `MiniCPMDuplexCore`), and add an assertion to
  `Packages/MiniCPMDuplexUI/Tests/MiniCPMDuplexUITests/PreviewFixtureTests.swift`.

Render with the `xcode` MCP server (user scope, `xcrun mcpbridge`; Xcode must be running):
- First call per session: `XcodeOpenWorkspace` with `/Users/sakura/workspace/minicpm-macos/App/MiniCPM.xcodeproj`
  (this is what triggers the user's one-time agent approval) → keep the returned `workspaceIdentifier`.
- `RenderPreview` takes project-organization paths, not filesystem paths: `MiniCPMDuplexUI/Sources/MiniCPMDuplexUI/…`
  (find them with `XcodeGlob`), plus `previewDefinitionIndexInFile` (0-based `#Preview` order in the file).
  It returns a PNG path — open that image to inspect the snapshot. Variants: `previewVariantOverrides`
  (`Color Scheme`, `Contrast`, `Control Borders`); locales `zh-Hans` / `en` / `zh-Hant-TW` / `zh-Hant-HK`.
- `.task`-based async seeding is captured in static snapshots (verified 2026-12-12 on `主窗口 · 今日流`).

## 2. Build & test

```sh
swift build --package-path Packages/MiniCPMDuplexUI
swift test  --package-path Packages/MiniCPMDuplexUI
```

App: `xcodebuild -project App/MiniCPM.xcodeproj -scheme MiniCPM -destination 'platform=macOS' analyze`, or the
`xcode` MCP `BuildProject` / `GetBuildLog`. If a check cannot run, report it as blocked with the exact cause —
don't substitute a weaker one.

## 3. Real app (behavior, windows, menu bar, HUD)

Debug app: `~/Library/Developer/Xcode/DerivedData/MiniCPM-*/Build/Products/Debug/MiniCPM.app`.
Current launch flags (read `LaunchArguments` call sites in `App/MiniCPM/App/MiniCPMApp.swift` and
`MacMainWindowView.swift` for the live list; flags are draft-era and may be replaced):
`-surface <plain|xuan|lab>` · `-accent-color <celadon|indigo|wisteria|cerulean>` · `-appearance <system|light|dark>` ·
`-companion <collapsed|expanded>` · `-perf` · `-onboarding`.

```sh
open -n "$APP" --args -surface xuan -accent-color indigo -appearance dark
```

The real app has no model loaded unless the user's saved model directory autoloads; use previews for seeded states.

## 4. cua-driver checks

1. `list_windows({app:"MiniCPM"})` → `pid`, `window_id` (main window, `⌥⌘P` diagnostics, HUD panel, redaction window).
2. `get_window_state` with a narrow `query`; act by element token via `run_steps`; `verify_state` at checkpoints.
3. Check what previews cannot show: window chrome/toolbar, `NavigationSplitView` collapse, MenuBarExtra, HUD
   non-activating behavior, global `⇧⌘L`, focus/keyboard flow, VoiceOver labels (AX tree), resize behavior down to
   the window minimum.
4. Theme sweep: relaunch per `-surface × -accent-color × -appearance` combination you touched; screenshot each.

## 5. Report

State the evidence tier per claim: compiled · preview-rendered · observed in running app (cua-driver) ·
hardware-dependent (`[待实测]`). A build does not prove a layout; a preview does not prove window/AX behavior.
