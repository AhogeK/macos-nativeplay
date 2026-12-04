# Progress

This file is a version and milestone ledger. It is not a task list.

## v0.2.0

Milestone baseline for explicit stream modes, SDR/HDR paths, 1440p/4K upscaling, and frame generation. Historical tag:
`v0.2.0-fg-baseline`.

## v0.2.0+develop

- Branch split: `master` is public-facing, `develop` is AI-enabled.
- README rebuilt around the three current modes and real settings.
- Release workflow restricted to milestone tags and manual dispatch.
- vendored libevent rebuilt for macOS 26 CI compatibility.
- AI engineering structure introduced on `develop`.
- Packaging reports vendored dependency drift; updates stay manual and verified.
- Minimum macOS raised to 27; CI targets the `xcode-27` runner.
- 720p/Unit 1 experiments were rejected and reverted to HEAD `25d058c`; the restored
  1080p SDR frame-generation baseline was observed at 120 fps.
- Restoration Phase A groundwork: Gate 0 capture, typed `RestorationMode` with migration,
  `clearfrag` primitives with a compile test, and a typed budget policy. Task 5 wired Classic.
- Task 4 offline probe: `--restore` modes, GPU timing, 0-ULP zero-residual gate, and synthetic
  4K→1080p HEVC/Gate 0 fixtures. Timing, residual, and chroma pass; classic is a luma-only
  bilateral plus a grainless wide-tap deband, with reproducible HEVC PSNR/SSIM above Off,
  strong-edge text identical, 0 ULP, and <1.5 ms; ad-hoc scene metrics withdrawn. Option A accepted; Task 5 wired;
  Gate A partial: Classic resolves banding; no flicker/ghosting/texture smoothing; GPU <1 ms;
  text readable but not crisp; 55–60 fps traced to upstream arrival cadence (`in` = 58) in both
  Classic and Off, not to restoration.
- Phase A sealed: two commits pushed to develop and master; master received only the 12
  non-AI cherry-picks. `Task 7` is now the next gate.
- Phase B Tasks 0-2A delivered: token-bound FrameDump, separate clamped-CAS probe pass, and early-stop
  GO with recorded GT gap; training and model work are recorded in later Task 4 entries.
- Review fixes: biplanar CbCr copy uses tight rows and both channels; ten-bit codes shift right 6;
  CAS dark-edge inversion clamped; decoder token moved past guards; CAS timing warmed up.
- CAS second pass costs 0.188-0.257 ms after warm-up; strict 3x3 clamp kept over ~0.15 ms target.
- HEVC arms: Off 29.6976/0.968604, Classic 29.7263/0.970293, CAS 29.9663/0.970272 PSNR/SSIM;
  CAS top1% 0.6081 vs GT 0.7051.
- Task 0 attribution accepted: 1:1 Off/Classic/Native comparison; Classic and window stretch ruled
  out as softening sources; continue to Task 1. Report:
  `.omp/report/2026-12-03/restoration-b/attribution.md`.
- Review fixes: shader strength is applied once after deband; `strength=0` skips the branch.
  README `V` row restored. New regression failed before the fix and passes after.
  121 XCTest + 17 Swift Testing pass. Diagnostic/probe secondary gaps are deferred and documented.
- Settings dropdowns skip mutation while their menu tracks and normalize after close; stale or
  duplicate checkmarks are fixed.
- Phase B Task 3 delivered: 4K-derived luma GT, four low-latency x265 QP bands (22/28/34/40),
  16 train + 16 validation synthetic pairs and four 30-frame real held-out clips with packet stats.
  Metric scale fixed to `[0, 1]`; CAS baseline `0.6081` top1%, `0.188–0.257 ms` second pass.
- Task 3 review fixes: source leakage removed with disjoint 4K shots and pan seeds; static loops
  replaced by dynamic overlays/pan; GT/degraded stored as BT.709 tv-range raw Y `[16, 235]`;
  the initial contract tests passed and `0.6081`/`0.7051` gradient baseline was reproduced.
- Task 3 second review: corrected double range compression, added encoder input color flags, moved
  PSNR/MAE into `metrics.py`, added text ROIs and pilot-limit notes. Dataset v3 SHA
  `8fb04488…`, 11 contract tests pass, white peak 235, range 16..235, PSNR medians
  43.038/40.075/37.732/34.881 dB, frame offset 0 wins; committed locally as `8eeeac3`.
- Task 4 artifacts delivered with decision withdrawn pending diagnostic: ablation trained only
  200 updates (20 batches/epoch) with zero-init residual head and epoch-1 checkpoints; Off/CAS used
  different evaluation paths and held-out metadata conflicts with the 420v decoder contract.
  Diagnostic: `.omp/report/2026-12-03/restoration-b/task4-diagnostic.md`; no Task 4A.
- Task 4 route 1 delivered (prior rejection withdrawn; next entry records the correction):
  v4 dataset, 9 converged ablations, delta-domain same-domain metrics, and four-clip held-out gates.
  Report: `.omp/report/2026-12-03/restoration-b/loss-ablation.md`.
- Task 4 rejection withdrawn after adapter audit; route 1 is Native 1080p Classic + Clamped CAS.
  Fixed 1440p/4K scaling is no longer a goal; no scaling code is removed in this round.
- Native Classic + Clamped CAS runtime implemented under the approved short design: effective-mode
  gate, precompiled Metal pipeline, isolated texture B, zero-cost strength 0, persisted strength,
  C-key A/B bypass, and `classic+cas` HUD. Full Swift suite passes; PS5 A/B not run yet.
- CAS review fixes applied: separator regression test, bypass note, texture B size check, and
  design/logging alignment. Build and full test suite rerun after the fixes.
- Packaged local build 89 for Native Classic vs Classic+CAS PS5 A/B; no runtime commit yet.
- Log later parsed: Classic GPU median 0.990 ms vs Classic+CAS 1.205 ms, no drops; visual effect
  weak. CAS remains unaccepted and uncommitted.
- Changed CAS default to `0.0` with TDD; 143 XCTest + 17 Swift Testing pass; local app repackaged.
- Wrote Neural v2 three-gate implementation plan; no experiment run yet.
- Gate 1 passed: layered softening with one calibration, 19.36% mean gradient drop, CAS baseline
  between Off and GT; calibrated dataset locked for six Gate 2 runs.
- Gate 2 completed with six runs; no candidate passed because local overshoot exceeded `4 codes`.
  Gate 3 and Metal kernel remain blocked; report `neural-v2-gate2.md` written.
- Wrote read-only overshoot attribution: mixed physical peak restoration and ringing; Gate 2 STOP
  stands, v3 clamp-first design needs approval before work starts.
- Clamp-First v3 closed the 1x CNN path after visual arbitration and Off/CAS ringing baselines.
  CAS remains the verified 1080p runtime at default `0.0`; no Task 4A kernel.
- Audited Native final presentation: no app-side bilinear pass, but fixed 1920x1080 drawable is
  compositor-scaled on HiDPI windows. Documented as a separate future experiment, not a fix.
- Native temporal fusion probe completed with hard STOP: zero overshoot and lower MAD, but no
  visible gain and consistently lower edge gradient than Classic+CAS; no runtime work started.
- Explicit Clamped CAS option replaced the hidden slider and transient bypass. Settings now shows
  Off/Low/Medium/High, persists current and last non-zero levels, and `C` toggles Off to the last
  level (fallback Medium). Rebuilt UI and full Swift suite verified; committed in `f62edd7`.
- Added staged-path guard and local pre-commit hook to reject mixed AI/public commits. Synced the
  clean public tree to `master` in `3b1646d`; left the already-pushed mixed `f62edd7` unrewritten.
- Completed deep research on optional AI perceptual enhancement: audited 55 sources, ran local
  MPSGraph timing on M2 Max, and approved only an offline 1:1 A/B proof before any runtime work.
- Approved revised Gate A and targeted 1x photoreal weight search for AI perceptual enhancement.
  Full 1080p I/O graph, MPSGraph vs Core ML compute plans, 300-frame p50/p95; no training or runtime
  code yet. Gate B now separates static MAD from flow-warped motion stability.
- Gate A full-graph benchmark complete: MPSGraph passes at 5x24 and 6x24; Core ML fails all rows.
  Photoreal 1x weight search found GameSmooth 24x8 as the only clean runtime-shape candidate, but it
  misses strict p50 by 0.562 ms and has a TAA-domain caveat awaiting user decision.
- AI perceptual Gate A and Step 1 archived at
  `.omp/report/2026-12-04/ai-perceptual/gate-a-step1.md`. Heavy photoreal SPAN and RealPLKSR probes
  found no visible quality ceiling over Classic+CAS; MPSGraph timing passed only at 5x24/6x24.
  No LPIPS/PatchGAN training or runtime AI option was started.

## Planned versions

- `v0.3.0`: Phase 1 queue and latency work after real-console measurement.
- `v0.4.0`: Phase 2 independent GPU compute path.
- `v1.0.0`: after full real-console validation.

## Rule

A version entry records delivered outcome, not every intermediate edit. Verify against git history before citing a
version.
