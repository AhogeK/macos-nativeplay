# Plan: Task 3 dataset review fixes Date: 2026-12-03 · Status: completed

## Objective

Remove train/validation source leakage, replace synthetic-only static training data with selected
Tears of Steel 4K shots plus dynamic UI overlays, enforce BT.709 limited-range Y, align gradient
metrics with Task 2A, and regenerate the manifest. No commit and no Task 4 work.

## Verified facts

- `dataset.json` has shared GT/degraded SHA-256 between train and validation on three scenes and
  all ten hashes on `motion_vegetation`.
- `build_gt(clip_dir, scene)` ignores role/clip and reuses the same source for both splits.
- Static `-loop 1` charts produce only three unique degraded hashes out of ten on `hud_text light`.
- Current GT uses full-range `format=gray`; no BT.709/tv range is locked.
- Held-out paths point to the 12-02 Gate 0 dumps, captured before the Task 1 token fix.
- `metrics.py` uses a 1D gradient; Task 2A `measure.py` uses 2D x/y differences in a 900x300 ROI.

## Affected files

- `.omp/tools/restoration-b/dataset_spec.py`: role-specific source contract, video sources, color flags.
- `.omp/tools/restoration-b/metrics.py`: 2D image gradient and limited-range luma mapping.
- `.omp/tools/restoration-b/build_pilot_dataset.py`: 4K shot slicing, overlays, raw limited Y output.
- `.omp/tools/restoration-b/make_source_charts.swift`: transparent role-specific UI overlays.
- `.omp/tools/restoration-b/tests/test_dataset_spec.py`: hash overlap, dynamics, range, gradient tests.
- `.omp/design/restoration-b-data.md`, `.omp/report/2026-12-03/restoration-b/dataset-manifest.md`.
- `memory-bank/activeContext.md`, `memory-bank/progress.md`, restoration domain files.

## Steps

1. Keep RED tests for hash disjointness, dynamic frames, limited range, and 2D baseline reproduction.
2. Download eight selected Tears of Steel 4K PNG shots only; record CC BY 3.0 attribution and URLs.
3. Rebuild sources with role-specific shots, crop 3048x1714 then Lanczos to 1080p, and dynamic overlay.
4. Encode GT/degraded as raw limited-range Y; extract original Y without range stretch.
5. Regenerate `dataset.json`; verify all integrity tests and encoder PSNR/no-B evidence.
6. Update design, manifest, plan, and memory; report for review.

## Risks and non-goals

- Tears of Steel shots are high-quality 4K stills with deterministic pan, not full PS5 gameplay video.
  Held-out real frames remain the domain check; this is a pilot dataset, not a full training corpus.
- Actor portrait/privacy rights remain as stated by Blender/Xiph; use is technical research only.
- No Tensor flow training, no Task 4, no git write.

## Success criteria

- Train/validation GT and degraded SHA-256 sets are disjoint per scene; each synthetic clip has ten
  unique degraded hashes.
- GT bytes lie in `[16, 235]`; normalization uses `(code - 16) / 219`.
- `image_top1_gradient` reproduces `0.6081` and `0.7051` to four decimals.
- Encoder remains I/P-only; PSNR bands remain monotonic.
- All Python tests, boundary check, and diff check pass; no unauthorized commit or push.

## Outcome

- Eleven dataset contract tests pass: zero train/validation hash overlap, ten unique degraded hashes
  per clip, limited-range Y, white peak, text ROIs, PSNR known-error, 2D baseline, color flags,
  split disjointness.
- Eight distinct Tears of Steel 4K shots were fetched individually under CC BY 3.0; train and
  validation shots and pan seeds are disjoint.
- All synthetic frames are raw limited-range Y; measured range `16..235`, normalized by
  `(code-16)/219`; HUD/UI white peaks reach `235`.
- PSNR is `20*log10(219/rmse)` in `metrics.py`; medians `43.038 / 40.075 / 37.732 / 34.881 dB`
  with median MAE `1.135 / 1.594 / 2.092 / 2.729`.
- Frame offset `0` wins for every scene; shifted comparisons are 11–22 dB worse.
- Held-out is explicitly marked as 12-02 historical, pre-Task-1 token fix, temporary validation only.
- Report: `.omp/report/2026-12-03/restoration-b/dataset-manifest.md`; no commit and no Task 4 work.

## Second review round

The second review found and corrected:

- Double range compression: `build_gt` converted to limited-range YUV before the overlay, then
  applied a second `in_range=full:out_range=tv` conversion. HUD white was `218`, black floor `34`.
  The fixed chain keeps crop/Lanczos/overlay in full-range RGB and performs one final conversion.
- Encoder input color flags: rawvideo now declares `-color_range tv -colorspace bt709` and the
  matching primaries/transfer before `-i`.
- PSNR anomaly: the one-off script read 8-bit Y as `np.int16`, merging byte pairs and overflowing
  squares; its PSNR expression was correct, but the inputs were corrupt. PSNR/MAE are now only in
  `metrics.py`; the known-error test uses both `+10` and `-10` code errors, and a loader test keeps
  full-frame uint8 codes. Frame-offset audit shows offset `0` is uniquely best.
- Text ROI: `TEXT_ROIS` and per-pair `text_roi` cover train and validation HUD/UI text, including
  the validation HUD at `x=1140..1920`; `finish()` dead code was removed from the overlay generator.
- Pilot limits: design and manifest state that the constant pan is pipeline-validation content, not
  a Task 5 benchmark.

Eleven tests pass, observed range is `16..235`, white peaks are `235`, and the manifest SHA is
`8fb0448814afd6b9cd2ce94e0f52c2244adea65bfb5518f38db42fd9a298f22c`.

Second-review outcome: corrected pipeline, metrics, ROIs, and pilot documentation; all 11 tests,
boundary check, and diff check pass. No commit, no push, and no Task 4 work.
