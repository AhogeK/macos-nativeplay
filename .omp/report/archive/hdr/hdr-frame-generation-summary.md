# HDR Frame Generation Archive Summary

This file condenses the 2026-12-01 HDR frame-generation iteration reports. Raw superseded reports and full diffs were removed; conclusions are promoted to `memory-bank/domains/hdr-pipeline/` and `memory-bank/domains/frame-generation/`.

## Final mechanism direction

- Do not blend raw decoded frames as motion-compensated interpolation; that caused visible motion tearing.
- Proxy conversion must use the inverse of the attached transfer model before bit-depth reduction.
- Interleaved Cb/Cr requires a two-sample step for same-component neighbors.
- Near-static HDR text must bypass VT alternation and present native 10-bit frames with hysteresis.
- SDR must keep its fast path and must not be forced through HDR proxy conversion.

## Historical iteration sequence

The archive previously contained successive attempts around chroma-plane fixes, native raw fidelity, perceptual proxy, K11 smoothing, rational proxy, SIMD bypass, and static bypass. Each report embedded source diffs. They superseded one another and are not independent truths.

## Validation lesson

User-observed artifacts outrank report titles. The tested build's static text flicker and SDR latency observations were the deciding evidence, not the theoretical quality of a proxy.
