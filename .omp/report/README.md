# Report Index

This is the authority for report archives. Raw reports are evidence, not active guidance. Durable conclusions live in `memory-bank/domains/`.

Layout rule: reports are grouped by category, not by date. Dates remain in report titles and content.

## Restoration

- [Restoration Task 4](restoration/task4-probe.md) — chromaBicubic fixed; classic luma-only bilateral passes PSNR/SSIM and texture.
- [Restoration Task 5 wiring](restoration/task5-wiring.md) — Renderer wiring, HDR bypass, 60 Hz cadence, one-way budget lock, grainless deband.
- [Restoration complete report](restoration/task5-complete-report.md) — change inventory, code diff from `7010b19`, evidence, open options.
- [Phase B attribution](restoration/attribution.md) — 1:1 Off/Classic/Native comparison; Classic softening ruled out.
- [Phase B early stop](restoration/early-stop.md) — clamped CAS improves gradients/PSNR but stays below GT; GO to Task 3.
- [Phase B dataset manifest](restoration/dataset-manifest.md) — v3 pilot, one range conversion, corrected PSNR/MAE, split text ROIs.
- [Phase B loss ablation](restoration/loss-ablation.md) — v4 ablations; delta-domain refresh keeps Task 4A deferred.
- [Phase B Task 4 diagnostic](restoration/task4-diagnostic.md) — 200-update ablation, Off/CAS path mismatch, held-out metadata, CAS headroom.
- [Native CAS runtime review](restoration/native-cas-code-review.md) — isolated runtime, review fixes, full diff, build 89.
- [Native CAS A/B](restoration/native-cas-ab.md) — zero drops, +0.215 ms median GPU cost, weak visual gain; CAS default `0.0`.
- [Neural v2 Gate 1](restoration/neural-v2-gate1.md) — calibrated softening; CAS sits between Off and GT; GO to Gate 2.
- [Neural v2 Gate 2](restoration/neural-v2-gate2.md) — six converged runs; all failed local overshoot; STOP.
- [Neural v2 overshoot attribution](restoration/neural-v2-overshoot-diagnostic.md) — heldout fractions and GT envelope baselines.
- [Neural v3 clamp-first gates](restoration/neural-v3-gates.md) — 1x CNN path terminated; no Metal kernel.
- [Native presentation path](restoration/native-presentation-path.md) — Metal stays 1:1; HiDPI composite scale remains outside the app.
- [Native temporal probe](restoration/native-temporal-probe.md) — motion-aligned luma fusion stable but softer than Classic+CAS; STOP.

## Renderer latency

- [Low-latency Phase 0 instrumentation](renderer-latency/low-latency-phase0-instrumentation.md) — `fi` timing finding, trace fields, baseline commands.
- [High-buffer LLFI throughput](renderer-latency/high-buffer-llfi-throughput.md) — unstable around the 15 ms gate; no buffer rewrite.
- [High-buffer VTFRC](renderer-latency/high-buffer-vt-frc.md) — two-processor throughput passes; GO for bounded implementation study.
- [High-buffer VTFRC hard stop](renderer-latency/high-buffer-vtfrc-stop.md) — cadence passed but ghosting and banding failed.
- [LLFI anti-backlog report](renderer-latency/llfi-anti-backlog/report.md) — anti-backlog runtime reverted after it broke video; HEAD frame generation restored and verified at 120 fps.
- [Dynamic viewport scaling](renderer-latency/dynamic-viewport-scaling/report.md) — exact backing-pixel drawable, Fit/Zoom/Stretch, source-resolution preparation.
- [EWA final pass](renderer-latency/dynamic-viewport-scaling/ewa-gate-report.md) — EWA Lanczos upscale and downscale bilinear fallback.
- [FSR1 direct path](renderer-latency/dynamic-viewport-scaling/fsr-gate-report.md) — official FSR1 EASU+RCAS port, outside documented area range.
- [FSR banding fix](renderer-latency/dynamic-viewport-scaling/fsr-banding-fix-report.md) — RCAS SDR dither restored; user confirmed no banding; performance gate partial.

## Frame generation

- [30 fps frame-generation stutter](frame-generation/30fps-frame-generation-stutter-problem-report.md)
- [Route 2 low-res flow warp](frame-generation/route2-lowres-flow-warp.md) — Apple optical flow fails the 5 ms gate.
- [Local motion fuse](frame-generation/local-motion-fuse/report.md) — 16×9 local SAD bypass implemented; static control stable, fast-motion repro pending.

## Perceptual enhancement

- [AI perceptual Gate A and Step 1](perceptual/gate-a-step1.md) — compute boundary, weight search, heavy 1x probe, STOP before training.

## Super resolution

- [True SR research](super-resolution/sr-research/report.md) — Apple/Veyra/paper evidence and target-aware SR plan.
- [SR feasibility probe](super-resolution/sr-feasibility/probe.txt)

## AI workflow

- [Evidence audit](ai-workflow/evidence-audit/report.md)
- [Rollback patch](ai-workflow/rollback/720p-unit1.patch)

## Design and plans

- [AI engineering design](../design/workflow/ai-engineering-design.md)
- [AI engineering plan](../plans/workflow/ai-engineering.md)

## Archived clusters

- [AI workflow archive](archive/ai-workflow/)
- [Renderer latency archive](archive/renderer-latency/)
- [Frame generation archive](archive/frame-generation/)
- [HDR archive](archive/hdr/)
- [Restoration archive](archive/restoration/)

## Canonical destinations

- [Stream modes](../../memory-bank/domains/stream-modes/)
- [Renderer latency](../../memory-bank/domains/renderer-latency/)
- [Frame generation](../../memory-bank/domains/frame-generation/)
- [HDR pipeline](../../memory-bank/domains/hdr-pipeline/)
- [Restoration](../../memory-bank/domains/restoration/)
- [AI workflow](../../memory-bank/domains/ai-workflow/)
- [AI artifacts](../../memory-bank/domains/ai-artifacts/)

## Rules

- Do not add a report without updating this index in the same round.
- Do not create date-named report or research directories; use category/topic folders.
- Do not link to a file that has been moved into archive.
- Do not treat status words in archived plans as current.
