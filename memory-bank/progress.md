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
- Complete restoration report assembled with full code diff from `7010b19`.
  Open options: seal, further gap measurement, or a new sharpening workstream.
- Review fixes: shader strength is applied once after deband; `strength=0` skips the branch.
  README `V` row restored. New regression failed before the fix and passes after.
  121 XCTest + 17 Swift Testing pass. Diagnostic/probe secondary gaps are deferred and documented.
- Settings dropdowns skip mutation while their menu tracks and normalize after close; stale or
  duplicate checkmarks are fixed.

## Planned versions

- `v0.3.0`: Phase 1 queue and latency work after real-console measurement.
- `v0.4.0`: Phase 2 independent GPU compute path.
- `v1.0.0`: after full real-console validation.

## Rule

A version entry records delivered outcome, not every intermediate edit. Verify against git history before citing a
version.
