# Native Classic + Clamped CAS runtime change summary

Date: 2026-12-04 · Status: implemented and verified; awaiting user review before packaging / PS5 A/B

Patch: `.omp/report/restoration/native-cas-code-review.patch`
Design: `.omp/design/restoration/classic-clamped-cas-runtime.md`
Plan: `.omp/plans/restoration/native-clamped-cas-runtime-plan.md`

## Prior AI-only seal

The Task 4 adapter scripts, refreshed report, plans, and memory were committed locally as
`8a168395 docs: close Phase B Task 4 adapter audit and CAS design`. No push. The working tree was
clean before Swift changes.

## Runtime changes

- `Sources/FramePlanning/ClampedCasPolicy.swift` (new): `ClampedCasState` keeps persisted strength
  separate from the transient `C` bypass; `ClampedCasPolicy.isActive` gates the pass.
- `Sources/FramePlanning/OutputResolution.swift`: default `clampedCasStrength = 0.50`; product key
  added for reset.
- `Sources/FramePlanning/SettingsMigration.swift`: missing/invalid key falls back to `0.50`;
  stored value is clamped to `[0, 1]`.
- `Sources/PS5Stream/Renderer.swift`: prebuilds `clampedCasPipeline`, creates texture B with texture A,
  encodes the CAS pass only in `preRender`, copies from B only when active, reports `classic+cas`,
  and uses `effectiveRestoration` for the gate.
- `Sources/PS5Stream/SettingsPanel.swift`: `Crispness` slider shown only in Native + Classic;
  existing RCAS row rule unchanged.
- `Tests/FramePlanningTests/ClampedCasPolicyTests.swift` (new): six gate, persistence, budget-lock,
  bypass, slider-recovery, and reset tests.

## Four hard boundaries

1. **Effective mode gate.** `ClampedCasPolicy.isActive` consumes `RestorationMode.effective(...)`;
   a budget lock resolves Classic to Off and disables CAS. `restorationFrameBudgetMs` remains
   `1000/60 = 16.67 ms`, leaving ample margin over ~1.1–1.2 ms for Classic + CAS; no threshold change.
2. **Precompiled pipeline and isolated texture.** `clampedCasShaderSource` joins the startup Metal
   library and `clampedCasPipeline` is created in `init`; `clampedCasTexture` is created alongside
   `presentTexture` on size change. Clear writes A, CAS writes B, native copy reads A or B; no
   in-place pass.
3. **Settings and shortcut.** UserDefaults is read via `object(forKey:) == nil` logic in
   `SettingsMigration`; `C` was checked against all `PS5Stream` key handlers and had no conflict.
   `C` toggles only the transient bypass; slider changes and Reset clear it.
4. **Zero-copy cadence and tests.** CAS is encoded only in the existing `preRender` command buffer;
   `displayLinkTick` is unchanged. `strength == 0` submits no CAS encoder and native copy keeps
   reading texture A.

## Verification

- `swift build`: pass (only pre-existing AVFoundation deprecation warnings).
- `swift test`: 140 XCTest + 17 Swift Testing pass.
- `Tools/check-ai-boundary.sh`: 3 PASS.
- `git diff --check`: pass.
- Local app packaged after review fixes: `build/PS5Stream.app`, version `0.2.0-fg-baseline`, build 89.

## Review fixes after first patch review

- Restored the missing ` · ` separator with `RestorationModeLine.native(...)` and a regression test.
- Exposed `clampedCasBypassed`/`clampedCasNote`; the Crispness note appends `· bypassed`.
- Texture recreation checks both `presentTexture` and `casTexture` dimensions.
- Short design now says per-frame activation edges appear in telemetry, not an extra log line.
- Packaged locally as build 89 after these fixes; PS5 A/B is the remaining step.
