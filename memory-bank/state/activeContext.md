# Active Context

- 2026-12-08: CAS is telemetry only. `Renderer.swift` passes `render.x = 0`; stored levels cannot
  change the image. The user-facing CAS row and `C` shortcut are removed; persistence keys and level
  names remain internal. Settings popups now open below their button via `BelowPopUpButton`.
  README declares v0.3.3; the tag is created on master after public commits are picked.

## Current task (2026-12-08)
- Touchpad: physical click sends touch immediately; bare static/jitter touch is suppressed; only
  deliberate swipe past 0.25 forwards a bare touch. `0c07f36` gated all touches on click; reverted.
- TDD: `TouchpadGestureTrackerTests` plus `TouchpadForwardingTests`; pure mapping/tracker in
  `DualSenseTouchInput.swift`, wired through `Input.swift`. Full suite and app build pass.
- Veyra research sealed in `.omp/research/frame-generation/veyra-nrvideo-apple/report.md`; color-only 60→120 cannot
  guarantee no hollow, so midpoint 0.5 stays the smoothness-first baseline.
- Historical rollback: Unit 1 busy-VT and SDR 720p were reverted to `25d058c` after green flicker and 90 fps cap.
- Restored 1080p baseline: `in/shown 120 fps`, `no_pend 0`, FI 15–27 ms. Do not retry without a measured contract.
- Rejected patch: `.omp/report/ai-workflow/rollback/720p-unit1.patch`.
- Rejected plans: `.omp/plans/frame-generation/sdr-frame-generation-jitter.md` and
  `.omp/plans/frame-generation/sdr-fps-regression.md`.

## Current task: 1080p restoration
Plan: `.omp/plans/restoration/1080p-restoration.md`; design: `.omp/design/restoration/1080p-restoration-design.md`.
Phase A starts with Gate 0, not with a filter.
Current validation scope is the 1080p60 SDR source path only. HDR, output resolution (1440p/4K),
and 120 Hz frame generation are deferred to later rework and must not be mixed into Gate A.
- Task 1 implements `FramePacketStats`, per-packet NAL/IRAP/IDR stats in `HEVCDecoder`,
  `FrameDump.armSequence`, `packets.jsonl`, and `--dump-sequence` on `develop`.
- Four real SDR Gate 0 sequences were captured (HUD/text, saturated UI, dark gradient, motion);
  packet and 8x8 blockiness analysis is in `.omp/report/restoration/gate0.md`.
- Task 2 implements `RestorationMode`, cleanup migration, and the one-row Restoration control;
  `swift test` passes 106 XCTest cases plus 17 Swift Testing cases, and build 76 packages.
- Task 3 adds the Phase A shader primitives (`restorationLuma`; `restorationChroma` was later
  removed), `restorationMode`/`restorationStrength` uniforms, and the `clearfrag` entry-point test. Review
  aligned the chroma probe to the chroma sample position and made the gate return base bicubic
  chroma; live wiring was reverted during Task 3. Task 5 now wires it: Classic runs the bilateral
  branch and `cleanup` is no longer a live selector.
- Task 4 added `--restore off|legacyClear|classic`, `--restore-strength`, `--repeat`, GPU medians,
  16F ULP/LSB residual, and fixtures (synthetic 4K chart, 1080p GT, 3 Mbps HEVC, four corrected
  Gate 0 scenes, constant-chroma). Report: `.omp/report/restoration/task4-probe.md`.
- Task 4 gates: classic strength 0 is 0 ULP/0 LSB on five corrected Gate 0 frames; final classic
  deltas are 0.114–0.125 ms (max 0.247 Gate 0, 0.472 on the 30-frame scene4 run). The chroma fix
  and regression are in place; constant-chroma off is (235,217,238), rows 308/310 (146,136,148).
  The Left phase is correct (shiftX=+0.25, shiftY=0).
- Classic is luma-only: `baseChroma`, `restorationChroma` removed, 3x3 bilateral
  `exp(-(d*d)/0.0006)` with flat gate 0.003–0.02, then a grainless wide-tap deband (Task 5).
  Gate0 classic/off gradient ratios are 0.9943/0.9919/0.9865/0.9803; HEVC PSNR/SSIM
  29.7036–29.8092 / 0.9706–0.9772, at least off; strong text edges are identical to off; scene4
  30f `mad` ratio 0.985 (bilateral baseline).
- Grainless deband retained on reproducible HEVC evidence: frame 0 PSNR 29.7263 vs bilateral-only
  29.5636 and off 29.6976; SSIM 0.970293 vs 0.945553 and off 0.968604. Earlier ad-hoc plateau,
  top-5%, and high-pass table values are withdrawn. GPU +0.134–0.724 ms; strength 0 is 0 ULP.
- Shader strength is applied once after deband; `strength=0` skips the branch. `V` is documented in
  README. Diagnostic FrameDump pairing and probe-only secondary gaps are deferred, non-blocking.
- Settings popups skip mutation while `NSMenu` is tracking and normalize to exactly one
  checkmark after close; this fixes stale/duplicate dropdown checks.
- The first Gate 0 fixture was malformed (side-by-side Cb/Cr); the earlier "classic loses the green
  UI indicator" conclusion is retracted. Classic/legacy magenta is correct. Option A (strong-edge
  `>= off`) is accepted; Task 5 is wired.
- No strong block-boundary signal was found; Phase A should target deringing, edge protection,
  and chroma preservation, not a deblocking pass.
- Task 5 wiring, chroma fix, classic bilateral, tests, and Phase A archive are committed and pushed;
  Phase A is closed. The explicit CAS option below is the current uncommitted change.

## AI engineering direction
- `develop` is the working branch; `master` receives only cherry-picked non-AI commits.
- `AGENTS.md` is the behavior contract; product facts belong in `memory-bank/domains/`.
- Raw evidence belongs in category-first `.omp/report/<category>/<topic>/`; durable conclusions belong in domain packs.
- The published v0.3.0 tree uses exact backing-pixel scaling, SDR FSR1, HDR EWA, and bilinear downscale.
- `.omp/tools/check-ai-boundary.sh` is the executable AI-boundary gate.
- Dependency updates follow `memory-bank/cross-cutting/techContext.md`; minimum macOS is 27.0 and CI uses
  `xcode-27`.
- `AGENTS.md` adds plan-status sync (R2), task-boundary gates (R8), and shader verification (R22);
  R21 leaves the change pending user confirmation.

## Known prior findings

- Low Latency and Frame Generation are separate, honest modes; frame generation adds fixed
  cadence latency.
- HDR static text flicker was linked to alternating 8-bit proxy and native 10-bit presentation;
  static bypass with hysteresis is the chosen class of fix.
- The last known-good 1080p SDR path reaches 120/shown 120 on this Mac. The earlier 90 plateau
  was observed only after uncommitted experiments and is not a property of that baseline.

## Current uncertainty
- HDR white-edge and pairing behavior remain separate units; do not claim them from this change.
- A future 120 fps optimization must preserve the restored 1080p baseline and be measured against
  the same `in/shown/no_pend` log fields before it replaces it.
- Gate A: banding, flicker/texture, and GPU pass. Text/HUD readable but not "very crisp".
  55–60 fps is upstream: `in` drops to 58 at RX ≈35–41 Mbit/s in both Classic and Off;
  Low latency shows `pacer_hold`, VSync shows `no_pend`; GPU stays <1.3 ms.
- Complete Task 5 report with full code diff:
  `.omp/report/restoration/task5-complete-report.md`.
  Phase A is sealed and pushed; the crispness limit is accepted for Phase A.
- Phase B plan approved 2026-12-03: clamped CAS second pass, early-stop, corrected B/A+B definitions,
  Metal fp16 bridge, and async runtime interface. Tasks 0-2A complete; no training code yet.
- Task 0 report: `.omp/report/restoration/attribution.md`. Window stretch and Classic
  are ruled out as softening sources; the remaining gap is pre-restoration capture/HEVC and possibly
  PS5 upstream, which the current evidence cannot separate.
- Phase B Task 1: token-bound `FramePacketPairing` and stride-safe, testable `CopiedFrame`; the async
  dump queue holds only owned bytes. Plane 1 copies both Cb/Cr channels and ten-bit codes shift 6.
- Phase B Task 2: `clampedCasFrag` is a separate 1080p pass with sqrt-perceptual weights, shared
  RGB delta, strict 3x3 clamp, and `sharpenedP >= 0`; strength 0 is exact identity.
- Phase B Task 2A: GO to Task 3 with gap. CAS raises HEVC top1% gradient 1.093x and PSNR to
  29.966 dB but stays below GT `0.7051` vs `0.6081`; report:
  `.omp/report/restoration/early-stop.md`.
- Review findings fixed with RED→GREEN regressions: padded biplanar copy, ten-bit code shift, dark
  center edge inversion. Task 1-2A code and docs were sealed locally in two commits; no push.
- Phase B Task 3 review fixes: role-disjoint Tears of Steel 4K shots, dynamic UI overlays,
  limited-range BT.709 raw Y, zero train/validation hash overlap, and 2D baseline gradient reproduction.
- Task 3 second review: overlay stays full-range RGB with one final tv conversion; HUD white is 235,
  range 16..235; canonical PSNR `20*log10(219/rmse)` gives 43.038/40.075/37.732/34.881 dB
  (MAE 1.135/1.594/2.092/2.729); offset 0 is uniquely best; text ROIs are in `dataset.json`.
  Manifest `.omp/report/restoration/dataset-manifest.md`; 11 tests pass. Task 3 was
  committed locally as `8eeeac3`; no push.
- Phase B Task 4 route 1 delivered (prior rejection withdrawn; see 2026-12-04 note):
  exact step/cosine/full-frame+ROI training, and 9 converged 25-epoch runs (tiny/base/wide x
  Charbonnier/L1/L1+gradient). Corrected delta-domain PSNR: Off 39.3772, CAS 39.0474, models
  39.2511–39.3774 dB; identity arms equal Off exactly. CAS edge 0.36435 vs best model 0.35496.
  Report: `.omp/report/restoration/loss-ablation.md`.
- Held-out 420v gates: base/wide Charbonnier pass all four gates; tiny fails overshoot at 4.29 codes.
  Wide has scene1 MAD 1.154; base is the stable comparison at max overshoot 1.96 and MAD 1.004.
  Task 4A remains deferred; keep Classic + Clamped CAS and test it at runtime before retraining.
- Measurement regressions fixed: held-out overshoot uses 219 limited-range codes; baseline PNG
  positions map back to manifest frames; model output uses the shared SDR encode/decode adapter.
  Checkpoint evaluator: `.omp/tools/restoration-b/evaluate_checkpoints.py`.
- 2026-12-04 route decision: the Task 4A rejection is withdrawn because the absolute probe adapter
  penalized an effectively identity model by 0.593 dB. Fix is delta mapping
  `clip(off_probe + encode(model) - encode(degraded), 0, 1)`; validation must span all QP bands.
- Route scope is now strictly 1080p 1x Native SDR. Fixed 1440p/4K EWA+RCAS is removed as a goal;
  existing scaling code stays untouched this round. Next design:
  `.omp/design/restoration/classic-clamped-cas-runtime.md`.
- Native Clamped CAS runtime originally used `clampedCasStrength=0.5` and a transient `C` bypass.
  It is superseded by the explicit level option below; the pass gate is still Native + effective
  Classic + SDR + non-off level.
- Earlier CAS review fixes restored the ` · ` separator, added the settings note, and checked both
  texture sizes. The temporary-bypass note is superseded by the explicit CAS level option below;
  per-frame CAS edges stay in telemetry.
- Local app packaged at `build/PS5Stream.app` (build 89) after the review fixes; PS5 Native Classic
  vs Classic+CAS A/B is pending. Record HUD text, dark gradient, motion, GPU ms, and drops.
- Correction: `open -n` still logs to `~/Library/Logs/PS5Stream.log` via detached stdout redirect.
  A/B window 08:10:38–08:13:41: Classic GPU med 0.990 ms vs CAS 1.205 ms; no network/decode/log
  drops; visual effect still weak, so CAS remains unaccepted and uncommitted.
- CAS persisted default was first changed to `0.0`; the final shipped state is now an explicit
  `CAS` popup defaulting to Off, with `C` toggling Off to the last non-zero level.
- Neural v2 experiment plan approved at `.omp/plans/restoration/restoration-b-neural-v2.md`; three gates
  are Gate 1 (softening + CAS baseline), Gate 2 (mixed-QP convergence + hard gates), and Gate 3
  (1:1 visual arbitration).
- Neural v2 Gate 1 PASS after one sigma calibration: final ranges `0.35–0.40 / 0.47–0.53 /
  0.56–0.62 / 0.66–0.72`; mean validation edge drop `19.36%`, monotonic, CAS edge between Off
  and GT. Locked dataset `dataset-softened-calibrated`; Gate 2 may start.
- Neural v2 Gate 2 STOP: six runs converged, edge gain positive, but local overshoot ranges
  `17.54–26.54 codes`, all above the `<=4` hard gate. No candidates for Gate 3 or Task 4A.
- Overshoot attribution is mixed: GT-vs-degraded baseline reaches 202 codes / 14.2% mean pixels,
  while model-vs-GT reaches ~113 codes / 4.7%; Gate 2 STOP stays, but 1x neural is not dead.
  A v3 clamp-first design should reuse the locked dataset and separate physical peak restoration
  from ringing in the gate.
- Clamp-First v3 final ruling: 1x lightweight CNN path is terminated. The absolute GT ringing
  gate lacked Off/CAS baselines; those baselines also exceed it. `clamp-zero` is visually
  indistinguishable from `Classic+CAS` in 1:1 heldout strips and adds only `1.8%–3.3%` edge
  gradient; gated/constant add real overshoot. Keep CAS at default `0.0`; no Task 4A kernel.
- Native presentation audit: Metal decode/restoration/CAS/final drawable stay 1920x1080 with
  nearest copy. HiDPI windows still scale the fixed 1920x1080 CAMetalLayer drawable to backing
  pixels through Core Animation; exact filter is not app-controlled. This is outside the closed
  1x CNN scope; a dynamic final drawable needs separate approval and measurement.
- Conservative temporal fusion probe ran on four 30-frame real PS5 clips. It reduced MAD but was
  softer than CAS in every clip (`temporal/CAS` edge `0.870–0.944`) and showed no 1:1 visual gain.
  Hard STOP; no temporal training, Metal kernel, or capture-card workstream follows from it.
- `Left` is shiftX=+0.25, shiftY=0; only a future `TopLeft` capture needs a vertical field.
- 新边界 R23：除 `memory-bank/` 外，AI 产物统一放 `.omp/`；技能/harness 的路径要求不得覆盖此规则。
- 旧 `Tools/relight/` 等 AI-only 路径已迁入 `.omp/tools/`；`.research/`、`.superpowers/` 已删除。
- 整理完成：raw evidence 在 `.omp/research/`，AI 脚本在 `.omp/tools/`，参考路径已统一改写。
- Explicit CAS option delivered: `ClampedCasLevel` Off/Low/Medium/High maps to 0/0.25/0.5/1,
  persists `clampedCasStrength` and `clampedCasLastStrength`, and replaces the hidden slider and
  transient bypass. Settings displays a permanent `CAS` popup plus Native Classic SDR scope note;
  `C` toggles Off to the last non-zero level, falling back to Medium. README and settings agree.
  Rebuilt app AX showed `CAS Medium` and `Native Classic SDR CAS Medium · C disables`.
- Explicit CAS was committed in `f62edd7`; that public commit mixed AI-only and public paths.
  Its public tree was synced to `master` in clean commit `3b1646d`. Local guard `25382cd` and
  policy docs `211ff2d` now reject mixed staged commits. The published mixed commit was not rewritten.
- AI perceptual research: conditional GO for offline proof; MPSGraph conv at 960x540 measured
  2.864 ms (5x24), 5.645 ms (8x32), 15.105 ms (8x48). No photoreal 1x checkpoint was established.
- Revised Gate A full-1080p timing/weight search approved: 300 frames, p50 <= 6 ms, p95 <= 8 ms.
  Gate B motion MAD <= 1.05 withdrawn for flow-warped MAD plus visual arbitration; C1 unapproved.
- Gate A passed only at MPSGraph 5x24 (5.410/6.047 ms) and 6x24 (5.980/6.623 ms); Core ML failed.
  GameSmooth refused; heavy photoreal probes found no visible ceiling over Classic+CAS.
- Low-latency plan at `.omp/plans/frame-generation/low-latency-120hz-research.md`; VT emits `[T(n-0.5), F(n)]`,
  so real-frame floor is one 120 Hz beat. Build 96 added Phase 0 JSONL and per-event timing.
- Historical `fi: interpolated 18.66–51.60 ms` samples are SDR (`hdr 0`), not HDR proxy. Handoff:
  `.omp/report/renderer-latency/low-latency-phase0-instrumentation.md`.
- Phase 0 baseline: window Low latency decoded→present p50 `2.84 ms`; fullscreen VSync+FG
  GPU→present p50 `7.72 ms`; SDR `420v`, restoration off, CAS 0. Initial deadlock was fixed.
- VT LLFI probe: 1080p p50 `14.1–14.3 ms`, 720p `3.9 ms`; API variants did not explain App cost.
- Route 2 Apple flow full chain failed `p95 <= 5 ms` (best p50 `7.03 ms`); handwritten STOP was a
  false negative pending rerun; Route 1 tail is presentation/VSync alignment.
- High-buffer LLFI/VTFRC STOPPED; pair pacer midpoint 0.5 mandatory.
- develop a75f8c0 pushed; master ac0a67b picked 5f1d5e2, 6ba0d42, a75f8c0; v0.3.0 shipped
  dynamic scaling + FSR1 with 2.89 ms GPU p95.
- Strict 120/no-hollow guarantee unavailable; midpoint LLFI stays bounded tradeoff.
  Veyra report: `.omp/research/frame-generation/veyra-nrvideo-apple/report.md`.
- v0.3.1 pushed: develop b64d62b/a6acbc2/12544dc/b8afc95; master 35c0396/c92bbbd/aebdb90; tag v0.3.1.
