# Native Clamped CAS Runtime Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or
> superpowers:executing-plans. Steps use checkbox syntax.

**Goal:** Add a 1080p Native SDR-only second pass that applies the validated Clamped CAS shader
  after Classic, with zero cost when strength is zero.

**Architecture:** Gate on the effective restoration mode, not the raw setting. The clear pass writes
  texture A; a separate CAS pass writes texture B; the Native copy reads B only when active. Encoding
  stays in the existing `preRender` command buffer and budget callback.

**Tech Stack:** Swift 5.9, AppKit, Metal, XCTest/Swift Testing, FramePlanning policy types.

**Spec:** `.omp/design/restoration/classic-clamped-cas-runtime.md`

## Global Constraints

- Native 1080p SDR only: effective `restorationMode == .classic`, `outputResolution == .native`,
  `!isTenBit`, effective strength > 0.
- No fixed 1440p/4K scaling stage; existing scaling code and tests stay untouched.
- No second encoder when effective strength is 0; output must be bit-identical to Classic.
- Total GPU time remains in the existing `preRender` completion callback; budget threshold is 16.7 ms.
- Default persisted strength is 0.5 under key `clampedCasStrength`.
- `C` toggles a transient bypass only; it never overwrites the stored value.

## Review Focus

- Budget-locked frames must not run CAS on Off (`testBudgetLockedEffectiveModeDisablesCas`).
- Missing UserDefaults key must not mean zero strength
  (`testMissingStrengthUsesDefaultAndStoredValueIsClamped`).
- Temporary `C` bypass must recover on slider/reset (pinned by the two state tests).
- Non-Native and HDR frames must bypass the second pass (pinned by gate tests).
- Zero strength must not submit an encoder (`preRender` uses the same gate; shader identity is in
  `ShaderCompileTests`).

---

### Task 1: CAS policy and persistence

**Files:**
- Create `Sources/FramePlanning/ClampedCasPolicy.swift`
- Create `Tests/FramePlanningTests/ClampedCasPolicyTests.swift`
- Modify `Sources/FramePlanning/OutputResolution.swift`, `Sources/FramePlanning/SettingsMigration.swift`

**Interfaces:**
- Produces `ClampedCasState`, `ClampedCasPolicy.isActive`, `SettingsMigration.clampedCasStrength`,
  and `SettingsDefaults.clampedCasStrength`.

- [x] Step 1: write red tests for gate, budget lock, default/clamp, bypass, slider, reset.
- [x] Step 2: run `swift test --filter ClampedCasPolicyTests`, confirm compile failure.
- [x] Step 3: implement the policy types and settings helpers.
- [x] Step 4: run the filtered test, confirm 6 passes.

### Task 2: Renderer second pass and HUD

**Files:**
- Modify `Sources/PS5Stream/Renderer.swift`

**Interfaces:**
- Consumes Task 1 policy; produces `setClampedCasStrength`, `toggleClampedCasBypass`,
  `clampedCasStrength`, and the `classic+cas` mode line.

- [x] Step 1: add `clampedCasShaderSource` to the startup library and prebuild `clampedCasPipeline`.
- [x] Step 2: allocate texture B with texture A and gate only on the effective mode.
- [x] Step 3: encode the optional second pass in `preRender`; copy from B only when active.
- [x] Step 4: include CAS activation in HUD/telemetry and the existing budget observation.

### Task 3: Settings interaction

**Files:**
- Modify `Sources/PS5Stream/SettingsPanel.swift`

- [x] Step 1: add the `Crispness` slider row for Native + Classic.
- [x] Step 2: bind slider to `setClampedCasStrength`, so any change clears the bypass.
- [x] Step 3: keep the existing RCAS row rule unchanged.

### Task 4: Verification and review handoff

- [x] Step 1: `swift build`.
- [x] Step 2: `swift test`: 140 XCTest + 17 Swift Testing pass.
- [x] Step 3: `Tools/check-ai-boundary.sh` and `git diff --check`.
- [x] Step 4: write a code-change summary and full patch for user review before packaging/PS5 A/B.

## Outcome

- Implemented on `develop`; build and full test suite pass.
- Code changes are intentionally uncommitted so the user can review the full patch before packaging.

## Review fixes

- Restored the ` · ` separator with pure `RestorationModeLine` and a regression test.
- Exposed `clampedCasBypassed` and `clampedCasNote`; settings show `· bypassed`.
- Texture recreation checks both A and B dimensions.
- Design now says per-frame activation is observable in telemetry, not logged on every edge.
