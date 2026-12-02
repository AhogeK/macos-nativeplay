# Active Context

## Previous task (2026-12-02)

The Unit 1 busy-VT fallback and SDR 720p interpolation experiments were rejected and reverted
to HEAD `25d058c`. The 720p path produced green flicker and still capped at 90 fps.

The restored 1080p baseline was verified by the user and by the log at 13:12:53–13:13:27:
`fi: session started 1920x1080`, `in 120 fps, shown 120 fps`, `no_pend 0`, with
`fi: interpolated 15–27 ms` samples. Do not reintroduce the 720p scaler or the Unit 1 fallback
without a new measured contract.

The experiment patch is preserved at
`.omp/report/2026-12-02/rollback/720p-unit1.patch`. Plans are marked rejected:
`.omp/plans/sdr-frame-generation-jitter.md`, `.omp/plans/sdr-fps-regression.md`.

## Current task: 1080p restoration

Plan: `.omp/plans/1080p-restoration.md`; design: `.omp/design/1080p-restoration-design.md`.
Phase A starts with Gate 0, not with a filter.

- Task 1 implements `FramePacketStats`, per-packet NAL/IRAP/IDR stats in `HEVCDecoder`,
  `FrameDump.armSequence`, `packets.jsonl`, and `--dump-sequence` on `develop`.
- Four real SDR Gate 0 sequences were captured (HUD/text, saturated UI, dark gradient, motion);
  packet and 8x8 blockiness analysis is in `.omp/report/2026-12-02/restoration-a/gate0.md`.
- Task 2 implements `RestorationMode`, cleanup migration, and the one-row Restoration control;
  `swift test` passes 106 XCTest cases plus 17 Swift Testing cases, and build 76 packages.
- Task 3 adds the Phase A shader primitives (`restorationLuma`, `restorationChroma`,
  `restorationMode`/`restorationStrength` uniforms) and the `clearfrag` entry-point test. Review
  aligned the chroma probe to the chroma sample position and made the gate return base bicubic
  chroma; live wiring was reverted. `Classic` still runs the legacy deband branch; Task 4 owns the
  strength-0 LSB measurement and Task 5 owns the live mode wiring.
- No strong block-boundary signal was found; Phase A should target deringing, edge protection,
  and chroma reconstruction, not a deblocking pass.
- No commit or push for this restoration work.

## AI engineering direction

- `develop` is the working branch; `master` receives only cherry-picked non-AI commits.
- `AGENTS.md` is the behavior contract; product facts belong in `memory-bank/domains/`.
- Raw evidence belongs in dated `.omp/report/` archives; durable conclusions belong in domain
  packs.
- `Tools/check-ai-boundary.sh` is the executable AI-boundary gate.
- Dependency updates follow `memory-bank/techContext.md`; minimum macOS is 27.0 and CI uses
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
