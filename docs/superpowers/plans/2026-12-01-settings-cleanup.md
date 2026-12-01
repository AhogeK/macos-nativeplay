# Settings Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the obsolete upscaling-mode/target settings with one resolution selector, keep one fixed Clear upscaler, implement true Native output, add reset-to-defaults, and remove dead mode code.

**Architecture:** A small pure model in `FramePlanning` owns resolution sizes, defaults, and migration from old `UserDefaults` keys. `RenderView` consumes that model, owns renderer settings, and applies Native geometry. `SettingsPanel` presents the reduced surface and drives reset through existing setters/closures. Unreachable renderer paths are deleted; shared shader source stays intact because `EnhancementProbe` uses it.

**Tech Stack:** Swift 5.9, AppKit, Metal, CAMetalLayer, UserDefaults, Swift XCTest, existing `Tools/make-app.sh`.

**Spec:** `docs/superpowers/specs/2026-12-01-settings-cleanup-design.md`

## Global Constraints

- macOS deployment target is `26.0` (`Package.swift:11`).
- No new dependency.
- Do not mix in HDR/chroma/frame-generation repair.
- Fixed upscaler is Clear: EWA Lanczos plus the existing light luma RCAS at final fit.
- Native resolution is exactly `1920×1080`; 1440p is `2560×1440`; 4K is `3840×2160`.
- Defaults: cleanup `true`, low latency `false`, frame generation `false`, output resolution `.p2160`, sharpness `0.50`, HUD enabled `true`, HUD opacity `0.35`, audio volume `1.0`, vibration `0.2`.
- Reset must preserve `host` and `quitAction`.
- Reset must not quit or close the settings panel.
- Old keys `upscalingMode`, `targetResolution`, `rcasSharpness` are migrated and deleted.
- New keys are `outputResolution` and `upscaleSharpness`.
- Keep shared shaders used by `Sources/EnhancementProbe/main.swift`; only delete RenderView-owned pipelines/helpers that have no remaining caller.
- Do not commit. The user has not authorized git writes.

## Review Focus

- Native geometry: selecting Native must produce a `1920×1080` drawable and `contentsGravity = .resizeAspect`; verify in the geometry log and HUD during manual acceptance.
- Old settings migration and invalid values: old `off` maps to Native, old `crisp` to 4K, old `clear` keeps target; invalid new values fall back to defaults. Pinned by `OutputResolutionTests` and `SettingsMigrationTests`.
- Reset scope: product settings reset to the documented defaults but `host`/`quitAction` remain untouched. Pinned by `SettingsDefaultsTests.projectKeysExcludeConnectionPreferences` plus manual reset check.
- Native/sharpness UI divergence: Sharpness row must disappear on Native and return with value `0.50` after switching back to 4K or resetting. Pinned by manual panel check.
- Shared shader library: deleting RenderView pipelines must not break `renderShaderSource + clearShaderSource` compilation. Pinned by `ShaderCompileTests.testLiveShaderLibraryCompiles` in Task 4.

---

### Task 1: Pure settings model, defaults, and migration

**Files:**
- Create: `Sources/FramePlanning/OutputResolution.swift`
- Create: `Sources/FramePlanning/SettingsMigration.swift`
- Test: `Tests/FramePlanningTests/OutputResolutionTests.swift`
- Test: `Tests/FramePlanningTests/SettingsMigrationTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `public enum OutputResolution: String, CaseIterable` with cases `.native`, `.p1440`, `.p2160`, `public var size: (width: Int, height: Int)`, `public var label: String`.
  - `public enum SettingsDefaults` with static values `cleanup`, `lowLatency`, `frameGeneration`, `outputResolution`, `sharpness`, `hudEnabled`, `hudOpacity`, `audioVolume`, `vibration`, and `productKeys: [String]`.
  - `public enum SettingsMigration` with `public static func outputResolution(from values: [String: Any]) -> OutputResolution` and `public static func sharpness(from values: [String: Any]) -> Double`.

- [ ] **Step 1: Write the failing resolution/default tests**

`Tests/FramePlanningTests/OutputResolutionTests.swift` must assert:
- `OutputResolution.native.size == (1920, 1080)`, `.p1440.size == (2560, 1440)`, `.p2160.size == (3840, 2160)`.
- `OutputResolution.native.label == "Native"`, `.p1440.label == "1440p"`, `.p2160.label == "4K"`.
- `SettingsDefaults.productKeys` contains `cleanup`, `lowLatency`, `frameGeneration`, `outputResolution`, `upscaleSharpness`, `hudEnabled`, `hudOpacity`, `audioVolume`, `vibration`.
- `SettingsDefaults.productKeys` does not contain `host` or `quitAction` or `stage2DebandV1`.

- [ ] **Step 2: Write the failing migration tests**

`Tests/FramePlanningTests/SettingsMigrationTests.swift` must assert:
- `outputResolution(from: ["outputResolution": "native"]) == .native`.
- `outputResolution(from: ["outputResolution": "p1440"]) == .p1440`.
- `outputResolution(from: ["outputResolution": "bogus"]) == .p2160`.
- No new key: `["upscalingMode":"off"] -> .native`, `["upscalingMode":"crisp"] -> .p2160`, `["upscalingMode":"clear","targetResolution":"p1440"] -> .p1440`, empty -> `.p2160`.
- `sharpness(from: ["upscaleSharpness": 0.2]) == 0.2`.
- `sharpness(from: ["rcasSharpness": 0.7]) == 0.7` when `upscaleSharpness` is absent.
- `sharpness(from: ["upscaleSharpness": 2.0]) == 1.0`, `sharpness(from: ["upscaleSharpness": -1.0]) == 0.0`, empty -> `0.50`.

- [ ] **Step 3: Run the tests to verify they fail**

Run: `swift test --filter 'OutputResolutionTests|SettingsMigrationTests'`
Expected: FAIL with `cannot find 'OutputResolution' in scope` or equivalent.

- [ ] **Step 4: Implement the pure model**

Implement the types and functions named in Interfaces. `outputResolution(from:)` checks `outputResolution` first, then old `upscalingMode`/`targetResolution`, then defaults. `sharpness(from:)` clamps finite numeric values to `0...1`.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter 'OutputResolutionTests|SettingsMigrationTests'`
Expected: PASS.

### Task 2: RenderView settings state, Native geometry, and reset API

**Files:**
- Modify: `Sources/PS5Stream/Renderer.swift:38-67` (remove old enums)
- Modify: `Sources/PS5Stream/Renderer.swift:123-130` (state initialization)
- Modify: `Sources/PS5Stream/Renderer.swift:348` (contents gravity)
- Modify: `Sources/PS5Stream/Renderer.swift:525-543` (pre-render output size)
- Modify: `Sources/PS5Stream/Renderer.swift:681-758` (setters)
- Modify: `Sources/PS5Stream/Renderer.swift:943-977` (geometry cache)
- Modify: `Sources/PS5Stream/Renderer.swift:1719-1775` (present/fit)
- Modify: `Sources/PS5Stream/Renderer.swift:1968-1978` (HUD mode name)

**Interfaces:**
- Consumes: `OutputResolution`, `SettingsDefaults`, `SettingsMigration` from Task 1.
- Produces:
  - `private(set) var outputResolution: OutputResolution`
  - `private(set) var sharpness: Double`
  - `func setOutputResolution(_ resolution: OutputResolution)`
  - `func setSharpness(_ value: Double)`
  - `func resetSettings()`
  - `private struct ReadyFrame { var resolution: OutputResolution }` replacing the old `mode` field.

- [ ] **Step 1: Replace old state with the new model**

Remove `UpscalingMode` and `TargetResolution`. Initialize:
- `outputResolution = SettingsMigration.outputResolution(from: UserDefaults.standard.dictionaryRepresentation())`
- `sharpness = SettingsMigration.sharpness(from: UserDefaults.standard.dictionaryRepresentation())`

After migration, write `outputResolution` and `upscaleSharpness`, then remove `upscalingMode`, `targetResolution`, and `rcasSharpness` from `UserDefaults`. Delete all other reads of those old keys.

- [ ] **Step 2: Implement setters and reset**

Implement `setOutputResolution(_:)`, `setSharpness(_:)`, and `resetSettings()`:
- `setOutputResolution` persists `rawValue` to `outputResolution`, prints `render: output resolution <label>`, calls `cacheGeometry()` on the main thread, then `resetPipelineState()`, then `onSettingsChanged?()`.
- `setSharpness` clamps to `0...1`, persists `upscaleSharpness`, prints `render: RCAS sharpness %.2f`, and calls `onSettingsChanged?()`.
- `resetSettings()` applies `SettingsDefaults` through `setCleanup`, `setLowLatency`, `setFrameGeneration`, `setOutputResolution`, `setSharpness`, `setHUDEnabled`, and `setHUDOpacity`. It must not touch `host` or `quitAction` or `stage2DebandV1`.

- [ ] **Step 3: Apply Native geometry**

In `cacheGeometry()`:
- Set `metalLayer.contentsGravity = outputResolution == .native ? .resizeAspect : .resize`.
- Compute `pixelWidth`/`pixelHeight` from `outputResolution.size` when Native; otherwise from bounds times backing scale.
- Keep all cached geometry fields consistent with the actual drawable.

- [ ] **Step 4: Use one fixed pipeline shape**

In `startPreRenderLoop()`, use `let out = self.outputResolution.size`. In `preRender(frame:slot:out:resolution:)`:
- Decode once with the Clear path at the stream's native 1080p.
- For `.native`, render one exact-copy pass from `presentTexture` into `slot.texture` with `copyPipelineHDR` (pool format is `.rgba16Float`); do not use EWA, MetalFX, EASU, RCAS, or Catmull-Rom.
- For `.p1440`/`.p2160`, use `ewaPipeline`/`ewaSDRPipeline` into the ready texture.
- Remove Crisp and Catmull-Rom branches.
- Set the telemetry `modeLine` to `native 1080p60 HDR10|SDR · Native 1920x1080` or `native 1080p60 HDR10|SDR · Clear <tier> <out.0>x<out.1>`.

- [ ] **Step 5: Update present and HUD**

In `presentReady(_:drawable:)`:
- Drop a ready frame only when `ready.resolution == .native` and drawable dimensions differ from `ready.out`.
- Apply final-fit sharpness only when `ready.resolution != .native` and the fit is not an exact copy.
- In the HUD, replace the mode switch with one line: Native uses `Native 1920×1080`; 1440p/4K use `Clear <tier> <out.0>×<out.1>`.

- [ ] **Step 6: Compile-check the task**

Run: `swift build`
Expected: BUILD SUCCEEDS. Ignore only the known pre-existing macOS 27.x static-lib linker warnings if they appear.

### Task 3: Settings panel with Resolution, hidden Sharpness, and Reset

**Files:**
- Modify: `Sources/PS5Stream/SettingsPanel.swift:13-31` (controls)
- Modify: `Sources/PS5Stream/SettingsPanel.swift:32-141` (init/rows)
- Modify: `Sources/PS5Stream/SettingsPanel.swift:145-207` (refresh/handlers)
- Modify: `Sources/PS5Stream/SettingsPanel.swift:209-243` (actions)

**Interfaces:**
- Consumes: `RenderView.outputResolution`, `RenderView.setOutputResolution(_:)`, `RenderView.setSharpness(_:)`, `RenderView.resetSettings()` from Task 2; `SettingsDefaults` from Task 1.
- Produces: no new public API.

- [ ] **Step 1: Replace mode controls**

Remove `upscaling` and `targetResolution` popups. Add one `outputResolution` popup with titles from `OutputResolution.allCases.map(\.label)` in declaration order. Add a `reset` button titled `Reset to defaults`. Remove the `Upscale` and `Target` rows; use one `Resolution` row.

- [ ] **Step 2: Update refresh and visibility**

`refresh()` must:
- Select `v.outputResolution.rawValue`.
- Set `sharpness.floatValue` from `v.sharpness`.
- Hide the Sharpness row when `v.outputResolution == .native`; show it otherwise.
- Set the note to `String(format: "Luma RCAS %.2f · Clear", v.sharpness)` for non-Native.
- Keep all other rows unchanged.

- [ ] **Step 3: Wire handlers**

- `outputResolutionChanged()` maps selected index to `OutputResolution.allCases[index]`, calls `renderView?.setOutputResolution(...)`, then `done()`.
- `sharpnessChanged()` calls `renderView?.setSharpness(Double(sharpness.floatValue))` and updates the note.
- `resetToDefaults()` calls `renderView?.resetSettings()`, `setAudioVolume?(SettingsDefaults.audioVolume)`, writes `SettingsDefaults.vibration` to `UserDefaults` key `vibration`, then `refresh()` and `done()`.

- [ ] **Step 4: Compile-check the task**

Run: `swift build`
Expected: BUILD SUCCEEDS.

### Task 4: Delete dead mode code and verify the shipped app

**Files:**
- Modify: `Sources/PS5Stream/Renderer.swift:69-77,101-122,357-423,760-777,1371-1437`
- Modify: `Sources/RenderShaders/RenderShaderSource.swift:65-77,103` (comment only)
- Modify: `Sources/RenderShaders/ClearShaderSource.swift:3` (comment only)

**Interfaces:**
- Consumes: all interfaces from Tasks 1–3.
- Produces: no new API.

- [ ] **Step 1: Delete RenderView-only dead paths**

Remove `RcasUniforms`, `presentPipeline`, `spatialScaler`, `spatialKey`, `clearSpatialEnabled`, `easuPipeline`, `rcasPipeline`, `easuTexture`, `lanczosVPipeline`, `horizontalTexture`, `lanczosTexture`, `spatialTarget`, `easuTargetTexture`, `lanczosTargetTexture`, `horizontalTargetTexture`, and their pipeline setup/reset references. Keep `fitPipeline`, `fitPipelineHDR`, `clearPipeline`, `clearPipelineEncoded`, `ewaPipeline`, `ewaSDRPipeline`, `copyPipeline`, and `copyPipelineHDR`.

- [ ] **Step 2: Update stale comments**

Change comments that describe product Off/Crisp paths to describe either the fixed Clear path or EnhancementProbe reference shaders. Do not remove shader functions used by `Sources/EnhancementProbe/main.swift:181-190`.

- [ ] **Step 3: Run the full test suite**

Run: `swift test`
Expected: all existing tests pass, including `ShaderCompileTests.testLiveShaderLibraryCompiles` and the new Task 1 tests.

- [ ] **Step 4: Check the diff**

Run: `git diff --check`
Expected: no output.

- [ ] **Step 5: Build the app**

Run: `Tools/make-app.sh`
Expected: `build/PS5Stream.app` is built and signed. Known pre-existing macOS 27.x static-lib linker warnings are acceptable.

- [ ] **Step 6: Manual acceptance**

Launch `build/PS5Stream.app`, open Settings, and verify:
- Rows are Stream, Clean-up, Latency, Frame Gen, Resolution, Sharpness, Monitor, Audio, Controller, Reset; no Upscale/Target rows.
- Choosing Native hides Sharpness; the geometry log shows `drawable=1920x1080 -> 1920x1080`; HUD shows `Native 1920×1080`.
- Choosing 4K shows Sharpness again; HUD shows `Clear 4K 3840×2160`.
- Pressing Reset restores the documented defaults and leaves `host`/`quitAction` unchanged.
- Do not commit.
