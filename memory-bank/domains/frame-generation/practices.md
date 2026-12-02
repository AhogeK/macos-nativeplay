# Frame Generation · Practices

## Change protocol

1. Write the behavior contract in `.omp/plans/`.
2. Read plan, source, interpolator, and renderer together.
3. Add or update focused tests before implementation when behavior changes.
4. Implement, run focused tests, then build the app.
5. Update this domain and `activeContext.md`.

## Verification

- Unit: scene-cut threshold, pair enqueue, stale generation, proxy conversion.
- App: HDR, SDR, 60 Hz, static text, motion.
- Device: user-visible latency and artifacts with the exact build recorded.

## Evidence rule

A newer report does not automatically supersede a user observation. Treat user-reported artifacts and latency as ground
truth for the tested build.

## Rejected busy-VT / 720p experiment

- The Unit 1 busy-VT fallback and SDR 720p interpolation path were rejected after a real run:
  the 720p build still reported `in 90` and introduced green flicker.
- Reverting to HEAD `25d058c` restored the 1080p path; the log then reported
  `in 120 fps, shown 120 fps` with `no_pend 0`, and the user confirmed the restoration.
- Do not reintroduce a reduced-resolution VT path or a real-frame cooldown without a new
  measured contract and a real-display artifact check.
- Rejected patch: `.omp/report/2026-12-02/rollback/720p-unit1.patch`.
