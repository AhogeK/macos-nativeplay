# Design: Classic + Clamped CAS in Native 1080p SDR

Date: 2026-12-04 · Status: approved and implemented; awaiting quick code review before PS5 A/B

Plan: `.omp/plans/1080p-restoration-b.md` · Probe evidence: `.omp/report/2026-12-03/restoration-b/early-stop.md`

## Intent

Measure the real visual ceiling of the already-validated low-cost sharpening path before reopening
neural training or any scaling work. The main line is 1080p 1x source restoration and controlled
sharpening. EWA Lanczos + RCAS to a fixed 1440p/4K intermediate is not real super-resolution and
adds a second compositor resample when the macOS window size changes, so it is removed from the
route as a goal. Existing scaling code and its tests stay untouched in this change.

## Approaches

1. **Native Classic + Clamped CAS** (chosen): reuse the `clearfrag` 1080p `rgba16Float` output, add
   one separate 1080p second pass, and present that texture. About 0.25 ms measured offline, no
   model, no chroma change, no output-resolution dependency.
2. Retrain a deblurring/perceptual CNN: needs new TAA-like degradation, mixed-QP validation, new
   loss and new gates. Higher cost and many simultaneous variables; defer until the cheap path is
   measured on PS5.
3. Fixed 1440p/4K EWA + RCAS: rejected for this route. It is resampling plus contrast sharpening,
   not high-frequency reconstruction, and a fixed intermediate texture is wrong for dynamically
   resized macOS windows.

## Gate conditions

`Clamped CAS` runs only when all are true:

- `restorationMode == .classic`
- `outputResolution == .native`
- `!info.isTenBit` (SDR frame)
- effective `casStrength > 0`

HDR, Off, and any non-Native resolution bypass the second pass. `FrameInfo.isTenBit` is already the
source-format authority; the HUD bypass must use the same value.

## Pass isolation

- `clearfrag` writes texture A: 1080p `rgba16Float`, same as today.
- `clampedCasFrag` reads texture A and writes texture B: separate 1080p `rgba16Float` render target.
  No texture is both source and destination in the same encoder.
- The existing Native copy/present step consumes texture B when CAS is active, otherwise texture A.
- Pipeline state is created lazily. When `casStrength <= 0`, `Renderer.swift` submits no CAS encoder
  and keeps the existing texture path, so output is bit-identical to pure Classic.

## Strength control and UI

- New persisted key: `clampedCasStrength`, default `0.5` (the value used by all offline Task 2A and
  held-out CAS evidence).
- `SettingsPanel.swift` gets a `Crispness` slider bound to that key.
- Visibility:
  - `Native + Classic`: show `Crispness`; existing RCAS `Sharpness` row remains hidden, as today.
  - Off or non-Native: hide `Crispness`; keep the current RCAS row rule unchanged.
- `Reset to defaults` restores `clampedCasStrength = 0.5`.
- Keep a keyboard toggle for A/B: `C` toggles the effective strength between `0` and the persisted
  value without changing `restorationMode`. The persisted value is not overwritten by the toggle.
- Set `clampedCasStrength` only through the slider; clamp to `[0, 1]`.

## Budget and observability

- The CAS encoder is added to the same `preRender` `MTLCommandBuffer`. The existing completion
  handler measures total GPU time and feeds `RestorationBudgetPolicy`; no separate timing path.
- Budget lock behavior is unchanged: three over-budget frames lock degradation for the stream or
  until the user changes mode; unlocking never oscillates.
- `modeLine` becomes `native 1080p60 SDR classic+cas` when the pass ran, and `... classic` when not.
  Telemetry records the same string. Slider and `C`-key changes print a one-line log; per-frame
  activation changes are represented in telemetry rather than logged every transition.
- A failed or skipped CAS pass must not be reported as `classic+cas`: the HUD value is captured from
  the same effective condition used to encode the pass.

## Files and tests

- Modify `Sources/PS5Stream/Renderer.swift`: strength state, gate, second render pass, copy source,
  HUD/telemetry, `C` key toggle.
- Modify `Sources/PS5Stream/SettingsPanel.swift`: `Crispness` row, visibility, reset, note text.
- Add settings default/migration for `clampedCasStrength` where `SettingsDefaults`/`SettingsMigration`
  already handle restoration settings.
- Reuse `Sources/RenderShaders/ClampedCasShaderSource.swift`; no shader math change in this step.
- Add focused tests for gate resolution/HDR/off/strength-0 and for settings persistence/reset; run
  shader compile tests plus build. No runtime code until this design is approved.

## Verification after approval

1. `swift build`; focused Swift tests; `Tools/check-ai-boundary.sh`; `git diff --check`.
2. Launch the exact local build in Native 1080p SDR; confirm HUD shows `classic` and `classic+cas`.
3. PS5 live A/B in the same scene: Classic vs Classic+CAS, including HUD text, dark gradient and
   motion; record the user's 1:1 visual judgment and log GPU ms/drop counts.
4. Only then decide whether neural retraining is worth restarting. No scaling path is opened.
