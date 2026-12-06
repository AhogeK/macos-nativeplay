# SDR Frame-Generation Jitter Unit Plan

Date: 2026-12-02 · Status: rejected — reverted to HEAD · Branch: `develop` · Unit: 1

## Objective

Remove the intermittent SDR Clear 4K + frame-generation picture jump without merging this work with the HDR fixes.

## Verified evidence

- `~/Library/Logs/PS5Stream.log` during SDR Clear 4K + frame generation:
  - `fi: interpolated 24.94 ms`
  - `fi: interpolated 27.48 ms`
  - `render: emit gap 32.0 ms ... queue 0/8`
  - `render: emit gap 42.7 ms ... queue 0/8`
- Source cadence is 60 Hz, so the source interval is about 16.7 ms.
- `Sources/PS5Stream/FrameInterpolator.swift` `submit` busy branch:
  - with `queuedFrame`, it emits the old real frame and queues the new one;
  - without `queuedFrame`, it stores the new frame and returns without emitting a real frame.
- `Sources/FramePlanning/FrameGenerationPlan.swift` returns two real outputs for a frame-generation real-only source interval.
- The current log contains `hdr 0` interpolation lines; this unit is SDR-only.

## Hypothesis

When VT takes longer than one source interval and the interpolator has no queued frame, the complement of the pair is held until VT completes. The presenter runs out of frames and emits a 32–43 ms gap. A correct fallback must preserve cadence without presenting a stale generated pair after the real frame.

## Scope

- In scope: `Sources/PS5Stream/FrameInterpolator.swift`, a focused pure policy if needed, and frame-generation tests.
- Out of scope: HDR EDR, HDR pairing, HDR clear-shader chroma, SDR static bypass behavior, menu behavior.
- No commit or push without separate authorization.

## Steps

1. Add a focused test for the fallback contract: a busy VT call that misses the source interval must emit a real frame and must not later emit a stale generated pair out of order.
2. Define the smallest state needed to distinguish an in-flight interpolated pair from a real-only fallback.
3. Implement the fallback in `FrameInterpolator.submit`/`finish`; keep the existing pair enqueue path as the only path for valid generated pairs.
4. Run focused tests, full `swift test`, `Tools/make-app.sh`, and a local SDR frame-generation smoke run.
5. Record the new behavior and verification in `memory-bank/domains/frame-generation/` and `activeContext.md`.

## Risks

- Dropping a valid generated frame can reduce smoothness; that is preferable to an out-of-order stale pair but must be measured.
- Reusing a real frame twice can create judder; use the existing `realOnlyOutputCount` contract.
- Buffer lifetime and attachments must remain valid until the VT callback returns.

## Acceptance

- No `render: emit gap` attributed to VT latency in the focused SDR smoke run.
- Focused tests and full test suite pass.
- App builds and links without Homebrew runtime dependencies.
- User-visible SDR static/menu behavior remains unchanged.

## Implementation record (2026-12-02)

- `FrameInterpolator.submit` now emits the current real frame whenever VT is still busy,
  sets `realOnlyFramesRemaining = 2`, and marks the in-flight pair for discard.
- Removed the unreachable `queuedFrame`/`queuedPrevious` path. A late VT completion no longer
  emits a stale midpoint or a duplicate real frame.
- `FrameInterpolator.finish` now only clears `busy`; valid pairs still use `onOutput`.
- Added `FrameGenerationPlan.realOnlyCooldownFrames = 2` and asserted it in
  `testRealOnlyFramesKeepTheDisplayBeat`.
- Focused `FrameGenerationPlanTests`: 17 passed.
- `swift test`: `Test Suite 'All tests' passed`; 17 tests in 4 suites passed.
- `Tools/make-app.sh`: build 74 produced; no Homebrew runtime dependency error.
- `git diff --check`: clean.

## Pending validation

- A local SDR frame-generation smoke run was not started because the user already had a live
  PS5Stream process (`PID 89885`, `--host <console-ip> --sdr`). Opening a second instance would
  violate the project rule against testing while the user is playing.
- User must restart the app from the newly built bundle and report whether `render: emit gap`
  disappears and whether SDR Clear 4K motion remains stable. Do not claim the user-visible fix
  until that observation exists.
- No commit or push has been made for Unit 1.

## Final outcome (2026-12-02)

The Unit 1 fallback was reverted with the rest of the uncommitted experiment after the real
run still reported `in 90` and the 720p follow-up produced green flicker. The restored HEAD
baseline reports `in 120, shown 120`; this plan is historical evidence, not current behavior.
