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
