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
- Restoration Phase A groundwork: Gate 0 capture, typed `RestorationMode` with migration, and the
  `clearfrag` restoration primitives with a compile test. Live activation remains gated on Task 4/5.

## Planned versions

- `v0.3.0`: Phase 1 queue and latency work after real-console measurement.
- `v0.4.0`: Phase 2 independent GPU compute path.
- `v1.0.0`: after full real-console validation.

## Rule

A version entry records delivered outcome, not every intermediate edit. Verify against git history before citing a
version.
