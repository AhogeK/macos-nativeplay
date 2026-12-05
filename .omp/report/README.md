# Report Index

This is the authority for report archives. Raw reports are evidence, not active guidance. Durable conclusions live in `memory-bank/domains/`.

## Current work

- [AI engineering design](../design/ai-engineering-design.md)
- [AI engineering plan](../plans/ai-engineering.md)
- [2026-12-02 true SR research](2026-12-02/sr-research/report.md) — Apple/Veyra/paper evidence and target-aware 2K/4K SR plan.
- [2026-12-02 restoration Task 4](2026-12-02/restoration-a/task4-probe.md) — chromaBicubic fixed; classic luma-only bilateral passes full PSNR/SSIM and texture; Option A gate accepted.
- [2026-12-03 restoration Task 5](2026-12-03/restoration-a/task5-wiring.md) — Renderer wiring, HDR bypass, 60 Hz cadence, one-way budget lock, grainless deband included; focused tests pass.
- [2026-12-03 restoration complete report](2026-12-03/restoration-a/task5-complete-report.md) — full change inventory, code diff from `7010b19`, evidence, and open options.
- [2026-12-03 restoration Phase B Task 0](2026-12-03/restoration-b/attribution.md) — 1:1 Off/Classic/Native comparison; Classic softening ruled out; continue to Task 1.
- [2026-12-03 restoration Phase B early stop](2026-12-03/restoration-b/early-stop.md) — clamped CAS improves gradients/PSNR but stays below GT; GO to Task 3 with gap.
- [2026-12-03 restoration Phase B Task 3](2026-12-03/restoration-b/dataset-manifest.md) — v3 pilot
  with one range conversion, corrected PSNR/MAE, split text ROIs, and historical held-out data.
- [2026-12-03 restoration Phase B Task 4](2026-12-03/restoration-b/loss-ablation.md) — v4 ablations;
  absolute-adapter rejection withdrawn; delta-domain refresh keeps Task 4A deferred.
- [2026-12-03 restoration Phase B Task 4 diagnostic](2026-12-03/restoration-b/task4-diagnostic.md) — 200-update ablation, Off/CAS path mismatch, held-out 420f metadata, and CAS headroom correction.
- [2026-12-04 Native CAS runtime](2026-12-04/restoration-b/native-cas-code-review.md) — isolated
  runtime, review fixes, full diff, and local build 89 handoff.
- [2026-12-04 Native CAS A/B](2026-12-04/restoration-b/native-cas-ab.md) — zero drops, +0.215 ms
  median GPU cost, weak visual gain; CAS default changed to `0.0`.
- [2026-12-04 Neural v2 Gate 1](2026-12-04/restoration-b/neural-v2-gate1.md) — calibrated
  layered softening, 19.36% mean edge drop, CAS between Off and GT; GO to Gate 2.
- [2026-12-04 Neural v2 Gate 2](2026-12-04/restoration-b/neural-v2-gate2.md) — six converged runs;
  all failed local overshoot; STOP before Gate 3.
- [2026-12-04 Neural v2 overshoot attribution](2026-12-04/restoration-b/neural-v2-overshoot-diagnostic.md)
  — heldout fractions, GT-vs-degraded physical baseline, and model-vs-GT ringing evidence.
- [2026-12-04 Neural v3 Clamp-First](2026-12-04/restoration-b/neural-v3-gates.md) — final
  arbitration terminates the 1x CNN path; Off/CAS GT-envelope baselines and visual strip evidence
  recorded, no Metal kernel.
- [2026-12-04 Native presentation path](2026-12-04/restoration-b/native-presentation-path.md) —
  Metal stays 1:1; a system composite scale remains on HiDPI windows, no app-side bilinear pass.
- [2026-12-04 Native temporal probe](2026-12-04/restoration-b/native-temporal-probe.md) —
  motion-aligned luma fusion was stable but softer than Classic+CAS; hard STOP.
- [2026-12-04 AI perceptual Gate A and Step 1](2026-12-04/ai-perceptual/gate-a-step1.md) —
  compute boundary, weight search, heavy 1x probe, and STOP before perceptual training.
- [2026-12-04 Low-latency Phase 0 instrumentation](2026-12-04/low-latency-phase0-instrumentation.md)
  — SDR `fi` timing finding, trace fields, baseline commands, and validity rules.
- [2026-12-04 Isolated VT LLFI probe](archive/2026-12-04/vt-llfi-isolated-probe.md)
  — 1080p Apple LLFI floor is ~14 ms; API, buffer, and QoS variants do not explain app cost.
- [2026-12-04 Route 2 low-res flow warp](2026-12-04/route2-lowres-flow-warp.md)
  — Apple optical flow fails the 5 ms full-chain gate; visual export prepared.
- [2026-12-04 Route 1 tail diagnosis](2026-12-04/low-latency-route1-tail.md)
  — Low-latency p95 is presentation/VSync alignment; steady fallback is a presentedTime event.
- [2026-12-04 High-buffer LLFI throughput](2026-12-04/high-buffer-llfi-throughput.md)
  - Apple LLFI throughput is unstable around the 15 ms gate; no buffer rewrite.
- [2026-12-04 High-buffer VTFRC](2026-12-04/high-buffer-vt-frc.md)
  - Two-processor VTFRC quality passes sustained gate; GO for bounded implementation study.
- [2026-12-05 High-buffer VTFRC hard stop](2026-12-05/high-buffer-vtfrc-stop.md)
  — cadence gate passed but motion ghosting and banding failed; runtime rolled back to `a149d3d`.

## Archived clusters

- [2026-11-28 expert review](archive/2026-11-28/) — expert handoff and implementation report.
- [2026-11-29 stage0 latency](archive/2026-11-29/) — presentation rounds and low-latency probes.
- [2026-11-30 enhancement, HDR, and frame generation](archive/2026-11-30/) — raw iteration evidence.
- [2026-12-01 HDR frame generation](archive/2026-12-01/) — iteration reports and regression forensics.
- [2026-12-04 VT LLFI probe](archive/2026-12-04/) — Apple 1080p floor is above the 12 ms gate.

## Canonical destinations

- [Stream modes](../../memory-bank/domains/stream-modes/)
- [Renderer latency](../../memory-bank/domains/renderer-latency/)
- [Frame generation](../../memory-bank/domains/frame-generation/)
- [HDR pipeline](../../memory-bank/domains/hdr-pipeline/)
- [Restoration](../../memory-bank/domains/restoration/)
- [AI workflow](../../memory-bank/domains/ai-workflow/)
- [AI artifacts](../../memory-bank/domains/ai-artifacts/)

## Open questions

- Verify current source before claiming any historical HDR or frame-generation fix is present.
- Re-measure SDR frame-generation latency on the exact build before changing latency architecture.
- Decide whether `Sources/EnhancementProbe` should remain public; current accepted decision is yes.

## Rules

- Do not add a report without updating this index in the same round.
- Do not link to a file that has been moved into archive.
- Do not treat status words in archived plans as current.
