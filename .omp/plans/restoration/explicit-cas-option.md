# Explicit CAS Option Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking. Execution here is native because the change is small,
> shared across four product files, and has no parallelizable slices.

**Status:** completed; UI and full-suite verification recorded.

**Goal:** Replace the hidden Clamped CAS strength/bypass interaction with a persistent four-level
option and a direct `C` toggle. The settings row is always visible; activation stays conditional.

**Architecture:** `ClampedCasLevel` owns the discrete strengths. `ClampedCasState` stores the current
level plus the last non-zero level. Renderer persists both keys and exposes level/toggle APIs.
Settings shows a permanent `CAS` popup; the note states Native Classic SDR scope.

**Tech Stack:** Swift 5.9, AppKit, XCTest, FramePlanning.

**Spec:** `.omp/design/restoration/explicit-cas-option.md`

## Global Constraints

- Allowed strengths: `0`, `0.25`, `0.5`, `1.0`; labels `Off`, `Low`, `Medium`, `High`.
- Default current level: `Off`; fallback last non-zero level: `Medium`.
- No transient bypass, no raw-strength slider, no new Restoration mode.
- CAS remains effective only for Native + effective Classic + SDR.
- Keep the old `clampedCasStrength` key; add `clampedCasLastStrength`.
- No commit without explicit authorization.

## Review Focus

- Stored out-of-range and intermediate values must snap to a valid tier.
- `C` at `Off` must restore the last non-zero level, not stay off.
- Current level `Off` must keep the second pass disabled.
- Popup checkmarks must stay singular under menu tracking.
- README must describe the same popup and `C` behavior.

---

### Task 1: Discrete level and state

**Files:**
- Modify: `Sources/FramePlanning/ClampedCasPolicy.swift`
- Modify: `Sources/FramePlanning/SettingsMigration.swift`
- Test: `Tests/FramePlanningTests/ClampedCasPolicyTests.swift`

**Interfaces:**
- `public enum ClampedCasLevel: String, CaseIterable, Sendable`
- `ClampedCasLevel.init(strength: Double)`
- `ClampedCasState(level:lastNonZeroLevel:)`
- `mutating func toggleLevel()`
- `var note: String`

- [x] **Step 1: Write failing tests**
  Asserted four strengths/labels, snapping of invalid and intermediate values, default `Off`,
  fallback last `Medium`, `C` toggling Off→Medium and High→Off→High, and the note text.

- [x] **Step 2: Run tests and verify they fail**
  `swift test --filter ClampedCasPolicyTests` failed because the level API did not exist.

- [x] **Step 3: Implement the enum/state and migration**
  Replaced transient bypass with current/last levels and added last-strength migration.

- [x] **Step 4: Run tests and verify they pass**
  `swift test --filter ClampedCasPolicyTests` passed 8 tests.

### Task 2: Renderer and UI

**Files:**
- Modify: `Sources/PS5Stream/Renderer.swift`
- Modify: `Sources/PS5Stream/SettingsPanel.swift`

**Interfaces:**
- `RenderView.clampedCasLevel: ClampedCasLevel`
- `RenderView.setClampedCasLevel(_:)`
- `RenderView.toggleClampedCas()`

- [x] **Step 1: Replace renderer state APIs**
  Loaded current/last levels from UserDefaults, persisted both APIs, reset to `Off`/`Medium`, and
  routed `C` to `toggleClampedCas()`.

- [x] **Step 2: Replace the slider row**
  Used an always-visible `CAS` popup with `ClampedCasLevel.allCases`, guarded popup selection
  during menu tracking, and a note stating Native Classic SDR scope plus the C target.

- [x] **Step 3: Build**
  `swift build` succeeds.

### Task 3: Docs and verification

**Files:**
- Modify: `README.md`
- Modify: memory files under `memory-bank/`

- [x] **Step 1: Update Settings table and keyboard table**
  Add the CAS row with Off/Low/Medium/High and describe C as Off↔last non-zero.

- [x] **Step 2: Run focused and caller tests**
  Run `swift test --filter ClampedCasPolicyTests`, `swift test --filter OutputResolutionTests`,
  and `swift test`.

- [x] **Step 3: Verify UI**
  Open the built app settings and confirm a visible CAS popup and scope note; the shared popup
  normalization covers a single checkmark (not separately counted in this UI pass).
UI evidence: rebuilt app settings showed `CAS` popup `Medium` and note
`Native Classic SDR CAS Medium · C disables` in the AX tree. Full Swift suite passed;
LSP diagnostics were clean on all changed Swift files.

## Self-Review

- Spec coverage: levels, persistence, `C`, visibility, gating, docs, and tests are assigned.
- Type consistency: enum/state APIs match renderer, settings, and test consumers.
- Failure modes: invalid stored values, zero level, menu tracking, and docs drift are covered.
- No commit step: not authorized.
