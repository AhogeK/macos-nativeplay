# Design: CAS disposition and Neural experiment restart

Date: 2026-12-04 · Status: approved

## Decision

Choose Option 2: keep the runtime CAS code, but change the persisted default from `0.5` to `0.0`.
CAS stays available as an A/B ruler via the Crispness slider and `C` key; it is not shipped as a
visible-quality upgrade. Restart the Neural line, but only after the degradation model and loss
design are rebuilt around upstream TAA/scale softening.

## Intent

The PS5 A/B showed no hard runtime regression: zero drops, no budget lock, and only `+0.215 ms`
median GPU cost. It also confirmed only a local contrast adjustment, not a material sharpness gain.
The goal now is to avoid paying that cost by default while preserving a low-cost comparison arm,
then test whether a learned 1x restorer can address softening that a strict 3x3 clamp cannot.

## Approaches

1. Roll back runtime CAS, keep only offline probe arm. Cleanest settings surface, but removes the
   controlled A/B ruler from the next binary. Rejected: the runtime is isolated and verified.
2. Keep runtime CAS with default `0.0`. Accepted: no default GPU cost, no UI/behavior surprise,
   and the same binary can compare Off/Classic/CAS during Neural evaluation.
3. Keep default `0.5`. Rejected: measurable GPU cost with no clear visual benefit.


## Goals

- Persisted `clampedCasStrength` defaults to `0.0`; Reset also restores `0.0`.
- Existing CAS tests, isolation, HUD state, and A/B key remain valid.
- Repackage a local build after the default change; do not commit without explicit authorization.
- Neural dataset degradation must create a 15–25% input edge-gradient drop before HEVC.
- Neural training must use an edge/structure-first loss and a non-zero residual head init.
- New models must pass 3x3 overshoot and text-ROI gates, then be judged by 1:1 visual comparison.
- Metal fp16 inference kernel starts only after a model is visibly better than Classic+CAS.

## Non-goals

- No claim that CAS improves image quality materially.
- No 1440p/4K output scaling, no 120 Hz frame generation, no upstream sharpening in renderer.
- No new dependency without a separate dependency review.
- No commit, push, or checkout of `master` in this step.

## Constraints

- Native 1080p60 SDR source only; HDR remains hard bypassed.
- Keep the existing limited-range BT.709 pipeline and QP 22/28/34/40 bands.
- Preserve zero SHA overlap across split sets and heldout clips.
- Existing overshoot/text-ROI gates are hard gates, not loss tuning aids.
- AI artifacts stay under `.omp/` and `memory-bank/` per R23.

## Design details

### CAS default

Change the default to `0.0` at the SettingsDefaults definition and update tests that pin the old
default. Slider range remains `[0, 1]`; user-selected values persist; `C` remains a transient
bypass of the stored value. Since `strength == 0` already submits no CAS encoder, the default is
free in normal use.

### Neural degradation pool

Add a controlled upstream-softening stage before x265: Gaussian blur `sigma 0.6–1.1` or a mild
downsample/re-upsample approximation. Validate the degradation by measuring 2D gradient on the
degraded input versus GT; require a 15–25% drop across the pilot clips before training. Keep all
current color/range and clipping rules. Do not change source shots or motion seeds unless the
degradation validation forces it.

### Neural loss

Replace identity-biased optimization with edge/structure-first training: increase Sobel/bandpass
gradient loss weight materially, initialize the residual head with small nonzero variance, and keep
L1/Charbonnier only as a stability term. Tune against the existing hard gates, not by weakening
them. First run a small controlled sweep; do not pay for a full architecture×loss matrix until the
degradation gate passes.

### Visual arbitration

Use `EnhancementProbe` to generate 1:1 crops of heldout frames for Off, Classic+CAS, and each
candidate model in the same domain. Proceed to Task 4A only when a candidate is visibly crisper
than Classic+CAS without false strokes and passes all numeric gates. If no candidate clears that
bar, stop the 1x Neural attempt and record the negative result.

## Approval needed

Confirm this design. Then I will change the CAS default, repackage, and write the separate
implementation plan for the Neural experiment before touching its training code.

## Completion note

CAS default was changed to `0.0` with red/green tests after approval. Build, full test suite
(143 XCTest + 17 Swift Testing), local packaging, boundary check, and diff check all passed.
