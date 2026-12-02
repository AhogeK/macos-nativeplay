# Regression 3ad504d Archive Summary

This file condenses the forensic report for commit `3ad504d`. Large embedded diffs and stale snapshots were removed because the commit remains in git history.

## Defect class

The regression mixed uncompensated raw-frame blending, inconsistent transfer treatment, and incorrect chroma neighbor stepping in the HDR proxy path. It also made low-latency and frame-generation behavior harder to reason about as separate contracts.

## Observed impact

- HDR motion tearing appeared with frame generation.
- Static HDR text showed brightness and sharpness flicker from alternating proxy and native presentation.
- SDR frame-generation latency did not improve from threshold-only changes.

## Accepted direction

- Promote stable modes: Low Latency suppresses frame generation; Frame Generation accepts its own latency.
- Use static bypass with hysteresis for near-static HDR frames.
- Validate SDR, HDR, 60 Hz, static text, and motion as separate cases.
- Keep product claims tied to measured builds, not archived report status.

## Source of truth

Current source and current user observations. This archive is historical evidence only.
