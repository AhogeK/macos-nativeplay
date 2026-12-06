# Native Temporal Probe · Verdict

Date: 2026-12-04 · Status: complete · Outcome: **STOP; no visible quality gain**

## Scope

Offline-only probe on the four existing 30-frame PS5 held-out sequences. No training, no
pretrained weights, no shader/Swift/runtime code, no scaling, and no commit. Code:
`.omp/tools/restoration-b/temporal_probe.py`. Evidence:
`.omp/research/frame-generation/temporal-probe/metrics.json`.

The probe aligned up to three earlier luma frames to the current frame with OpenCV Farneback flow,
fused only agreeing samples, and clamped the result to the current frame's local 3x3 envelope.
This is a conservative motion-compensated denoise/stability test, not proof that every possible
temporal algorithm is impossible.

## Numeric result

| Clip | Temporal / Off edge | Temporal / CAS edge | Max overshoot | Temporal MAD ratio |
|---|---:|---:|---:|---:|
| scene1-hud | 0.998 | 0.922 | 0.0000 / 0.00 codes | 0.672 |
| scene2-saturated-ui | 0.995 | 0.922 | 0.0000 / 0.00 codes | 0.942 |
| scene3-dark | 0.997 | 0.944 | 0.0000 / 0.00 codes | 0.800 |
| scene4-motion | 0.961 | 0.870 | 0.0000 / 0.00 codes | 0.911 |

The fusion reduced frame-to-frame MAD, especially in HUD/dark scenes, but did not increase edge
gradient. Every clip's 3x3 envelope overshoot stayed at zero. Relative to `Classic+CAS`, temporal
edge gradient is only 87.0%–94.4%; relative to Off it is 96.1%–99.8%.

## 1:1 visual arbitration

I inspected `scene1-hud-frame015-off-temporal-cas.png` and
`scene4-motion-frame015-off-temporal-cas.png` at 1:1. Temporal is close to Off, slightly calmer in
flat regions, but not sharper; `Classic+CAS` has visibly stronger edge definition. In motion, the
temporal panel does not recover texture detail and shows no crispness step. No ghosting or HUD
stroke change was visible, but the approved hard gate requires a visible gain over CAS, not merely
safety.

## Decision

**STOP.** The approved hard-stop condition was met: no visible improvement over `Classic+CAS`, plus
a consistent edge-gradient regression. Do not start temporal training, motion-compensated rendering,
Metal compute, or a capture-card workstream from this result. Keep the verified product baseline
unchanged: `Classic` plus user-invokable `Clamped CAS` with persisted strength `0.0`.

This verdict is limited to this conservative 1x temporal fusion probe. It does not prove that no
future temporal method could ever work; it proves this approved zero-runtime experiment does not
justify further investment now.

## Verification

- New focused tests: 5 passed.
- Probe ran on four clips × 30 frames; metrics and strips written under `.omp/research/`.
- No source, shader, product test, dependency, or setting change.
