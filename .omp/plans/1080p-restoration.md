# Plan: 1080p Restoration — Gate 0 + Phase A (revised)

Date: 2026-12-02
Status: in-progress — Gate 0 recorded; Task 3 shader primitives implemented; Task 4/5 pending
Design: `.omp/design/1080p-restoration-design.md`
Evidence ledger: `.research/20261202-1445-1080p-restore/evidence.jsonl`

Gate 0 report: `.omp/report/2026-12-02/restoration-a/gate0.md`

## Task status (2026-12-02)

| Task | State | Evidence / next |
|---|---|---|
| 1 Gate 0 capture | Done | Four scenes × 30 frames; Gate 0 report |
| 2 Mode, migration, UI | Done | Commit `2197e87`; `RestorationModeTests` |
| 3 Shader primitives | Implemented, not accepted | `ShaderCompileTests` green; strength-0 LSB unmeasured |
| 4 Offline probe | Not started | Needs `--restore` and a 4K→1080p HEVC fixture |
| 5 Renderer integration | Blocked | Task 4 numbers; `RestorationBudgetPolicy` absent |
| 6 Gate A live | Blocked | Real-console run and user visual judgment |
| 7 Phase B plan | Blocked | After Gate A |

## Review outcome (2026-12-02)

- Live `restorationMode` wiring was reverted; Task 3 keeps `ClearUniforms` fields only. `Classic`
  still runs the legacy `debandRGB` path through the `cleanup` alias until Task 5.
- `restorationChroma` now probes luma at the chroma sample position and returns the base
  `chromaBicubic` chroma when the gate rejects a neighborhood.
- `RestorationMode.shaderValue` was removed after the wiring revert; Task 5 must add the 0/1/2
  mapping with a test.
- Task 3's zero-residual requirement is structurally satisfied by `mix(..., 0)`; the Gate 0
  fixture LSB measurement remains Task 4 work.

## Objective

Restore detail already present in the 1080p SDR decode without the old pre-scale grain and without claiming
neural super-resolution. Phase A is a classical luma restoration plus chroma-guided reconstruction. Phase B,
a learned 1x restoration, gets its own plan only after Gate A.

Non-goals for this plan:

- no 2x/4x real-time neural SR; no 2K/4K supersampling acceptance;
- no HDR restoration in Phase A; HDR stays on the existing path;
- no runtime conditioning on packet bytes or BPP;
- no replacement of `OutputResolution.cleanup` with a second switch;
- no Phase B model code, training, or Metal kernel signatures.

## Evidence that constrains the design

- `Sources/PS5Stream/HEVCDecoder.swift:73-75` requests a 10-bit `x420` session for HDR and 8-bit
  `420v` for SDR.
- `Sources/PS5Stream/Renderer.swift:1313-1325` defines `cleaned = cleaning && !info.isTenBit`;
  restoration is SDR only.
- `Sources/RenderShaders/ClearShaderSource.swift:142-178` makes `debandRGB` add pre-scale luma
  grain. That is not restoration and must not run in the Classic path.
- `Sources/EnhancementProbe/NeuralUpscaler.swift:1-40` is hand-written Metal compute, not Core ML
  or MPSGraph.
- `Sources/PS5Stream/Renderer.swift:501` runs `preRender` on frame arrival; `displayLinkTick`
  (line 771) only wakes the render queue. A 60 Hz source can therefore receive one restoration
  pass and display at 120 Hz without a 120 Hz restoration pass.
- `Sources/PS5Stream/Renderer.swift:1358-1359` allocates `presentTexture` with `.rgba16Float`;
  `clprender`'s color attachment is also `.rgba16Float`. Do not introduce an 8-bit restoration
  intermediate.
- Gate 0 evidence from the design: packet bytes/pixels is not monotonic with artifact severity; it
  must not condition A or B.

## Hard contracts

- User-facing modes: `Off`, `Classic`, `Neural`. Phase A exposes `Off` and `Classic`; `Neural` is disabled.
- Internal debug mode: `legacyClear`, never selectable or persisted by the public UI.
- Storage is `restorationMode` with the old `cleanup` boolean as a non-authoritative alias; no second
  product switch.
- New install default: `RestorationMode.off` until Gate A passes.
- Migration: `cleanup=false -> off`; `cleanup=true -> classic`; absent/invalid -> off.
- Phase A activation is staged: shader primitives may land while `Classic` stays on the legacy deband
  path; activate the new branch only after Task 4 measurements and Task 5's one-way budget lock.
- A is luma restoration with chroma guided by restored luma; B is neural luma with the same chroma contract.
  Never A on luma then B on that output.
- HDR (`isTenBit`) bypasses restoration entirely.
- Intermediate luma is `r16Float`; no 8-bit restoration output.
- Fallback is one-way for the stream session: after repeated over-budget frames, degrade and lock until the user
  changes mode or reconnects. Do not auto-recover from measured off-state time.
- No main-thread wait for GPU completion; use the existing command-buffer completion path.

## Task 1 — Gate 0 sequence capture and packet statistics

Purpose: obtain real, continuous 1080p frames and packet structure before choosing any filter.

Files:

- `Sources/FramePlanning/FramePacketStats.swift` (new): pure classifier.
- `Sources/PS5Stream/HEVCDecoder.swift`: collect per-packet NAL types and emit stats.
- `Sources/PS5Stream/FrameDump.swift`: add sequence capture.
- `Sources/PS5Stream/main.swift`: parse `--dump-sequence <count>` and wire stats.
- `Tests/FramePlanningTests/FramePacketStatsTests.swift` (new).

Implementation:

1. `FramePacketStats`:
   - `bytes: Int`, `isIRAP: Bool`, `isIDR: Bool`, `receivedAt: CFTimeInterval`, `nalTypes: [UInt8]`.
   - `classify(nalTypes:bytes:receivedAt:)` marks IRAP for NAL type 16–21, IDR for type 19/20.
   - Sendable/Equatable; no AppKit/Metal dependencies.
2. `HEVCDecoder`:
   - collect the NAL type byte of each packet;
   - aggregate one `FramePacketStats` per submitted access unit;
   - call `onPacketStats?(stats)` after the packet loop.
   - Do not block decode on logging.
3. `FrameDump`:
   - keep the existing one-shot `Cmd+Shift+D` path;
   - add `armSequence(count:)` and `captureSequenceFrame`;
   - write `frame-%03d-y.pgm` and `frame-%03d-cbcr.pgm` (16-bit PGM, same layout as the existing one-shot);
   - append one JSON object per captured frame to `packets.jsonl`:
     `frameIndex`, `receivedAt`, `bytes`, `nalTypes`, `isIRAP`, `isIDR`;
   - write a small `README.txt` with capture count, path, timestamp;
   - auto-disarm after `count`; no unbounded frame retention.
4. `main`:
   - add `--dump-sequence <count>` (1...300) for startup arming;
   - wire `client.decoder.onPacketStats = FrameDump.notePacketStats`;
   - print the dump path once at arm time and once at completion.
5. Tests: `FramePacketStatsTests` for IRAP/IDR classification, empty NAL list, and byte preservation.

Gate 0 execution (real machine, SDR, Frame generation off):

- Run `build/PS5Stream.app` without `--hdr` (SDR is the default) and with `--dump-sequence 30`.
- Capture four 30-frame scenes: sharp HUD/text, saturated red/blue UI, dark gradient, fast motion.
- Keep artifacts in `.research/20261202-1445-1080p-restore/gate0/<scene>/`.
- Analyze NAL structure, IRAP frequency, bytes, blocking/ringing at 1:1 and 2x; record counts and representative
  frames.
- **Stop here.** Do not write Task 3's shader parameters until the Gate 0 findings are recorded.

Acceptance:

- 30/30 frames and 30 packet records (or a documented short capture) exist per scene;
- every record has a timestamp and NAL list; no claim of PTS where the decoder does not expose one;
- the app remains interactive; no frame is synchronously copied on the decode thread.

Result (2026-12-02): four 30-frame SDR sequences were captured; every frame has a packet record.
The 30-frame windows contain only NAL type 1, so GOP/B-frame structure is unknown. The 8×8
boundary/interior ratios are weak (0.98–1.20). Full numbers:
`.omp/report/2026-12-02/restoration-a/gate0.md`.

## Task 2 — Restoration mode, migration, and one-row UI

Purpose: make the switch honest and migration-safe before adding shader work.

Files:

- `Sources/FramePlanning/RestorationMode.swift` (new, if not already extracted).
- `Sources/FramePlanning/SettingsMigration.swift`.
- `Sources/PS5Stream/SettingsPanel.swift`.
- `Tests/FramePlanningTests/RestorationModeTests.swift` (new).
- `Tests/FramePlanningTests/SettingsMigrationTests.swift` (extend).

Implementation:

1. `RestorationMode: String, CaseIterable`:
   - `.off`, `.classic`, `.neural`, `.legacyClear` (internal);
   - `publicCases = [.off, .classic]` in Phase A; `.neural` is disabled;
   - `.legacyClear` is debug/offline only and never persisted by the UI.
2. `SettingsDefaults.restorationMode = .off`.
3. Migration:
   - absent `cleanup` -> `.off`;
   - `cleanup == true` -> `.classic`;
   - `cleanup == false` -> `.off`;
   - unknown persisted value -> `.off`; keep the old key as a non-authoritative alias.
4. UI:
   - replace the boolean row with one `Restoration` row: `Off / Classic`; `Neural` shown disabled with a tooltip
     explaining that Phase B is not available. Do not expose `legacyClear`.
   - The row is always per-resolution; no duplicate switch and no separate strength control in Phase A.
5. Tests:
   - defaults and migration truth table;
   - invalid value fallback;
   - `legacyClear` is not in `publicCases`;
   - persisted old boolean still reads the same mode after migration.

Acceptance:

- A fresh profile shows `Off`; a profile with `cleanup=true` shows `Classic`;
- no second switch exists; the old key is only an alias;
- tests cover true/false/absent/invalid.

Result (2026-12-02): implemented in commit `2197e87`. `RestorationModeTests` covers absent, true,
false, invalid, and the stored-value-over-alias cases; the one-row control shows `Off` and
`Classic` and keeps `Neural` disabled.

## Task 3 — Phase A shader primitives and compile tests

Purpose: add restoration after Gate 0 shows what artifact classes need; keep the shader entry-point test honest.

Files:

- `Sources/RenderShaders/ClearShaderSource.swift`.
- `Sources/PS5Stream/Renderer.swift` (`ClearUniforms` fields only in this task).
- `Tests/FramePlanningTests/ShaderCompileTests.swift` (extend existing compile test).

Implementation:

1. `ClearUniforms` gains:
   - `restorationMode: UInt32` — `0=off`, `1=classic`, `2=legacyClear`;
   - `restorationStrength: Float` — 0...1.
2. `restorationLuma` returns `float` (one luma value), not `float3`.
   Suggested signature:
   `float restorationLuma(texture2d<float> luma, float2 uv, float2 texel, float strength)`.
3. `restorationChroma` returns `float2`; it consumes the restored luma and the existing biplanar textures.
4. `clearfrag`:
   - `off`: exact current output;
   - `classic`: `mix(base, restored, restorationStrength)`; no grain, no `debandRGB` grain path;
   - `legacyClear`: old `debandRGB` output plus grain, for offline/debug comparison only.
5. Do not test helper functions through `MTLLibrary.makeFunction`. Test that `clearfrag` compiles and is an entry
   point; optionally test `library.functionNames` contains `clearfrag`, not `restorationLuma`.
6. `restorationStrength = 0` must be bit-identical or ≤1 LSB to `off` for the SDR fixture; this is a hard
   zero-residual contract, not a visual preference.

Result (2026-12-02): primitives and compile test implemented. `clearfrag` compiles and remains the
only entry point; `restorationLuma` and `restorationChroma` are helpers. The renderer still
runs the legacy deband path through `cleanup`, so the new branch is dormant until Task 5.

Acceptance:

- [x] `clearfrag` compiles in the shared SDR/HDR library;
- [ ] `restorationStrength=0` ≤1 LSB on the Gate 0 fixture — deferred to Task 4; structural
  identity only today;
- [x] no helper function is required to appear in `functionNames`;
- [x] `debandRGB` grain is absent from `classic`.

The 0.035/0.12 and 0.04/0.16 thresholds are provisional until Gate A tunes them on the fixtures.

## Task 4 — Offline probe before Renderer integration

Purpose: prove quality, zero residual, and GPU cost offline before touching live rendering.

Files:

- `Sources/EnhancementProbe/main.swift` (CLI, clear pass, fixture loading).
- `Sources/RenderShaders/ClearShaderSource.swift` (read/shared contract only; no runtime wiring).
- `.omp/report/2026-12-02/restoration-a/` (measurements, not runtime).

Implementation:

1. Add `--restore off|legacyClear|classic`, `--strength 0...1`, `--limit N`, `--repeat R`.
2. Input fixtures:
   - 4K clean source downsampled to 1080p as ground truth;
   - low-latency HEVC round-trip of that 1080p as distorted input;
   - real Gate 0 frames for visual confirmation, not for synthetic ground-truth scoring.
3. Run `off`, `legacyClear`, `classic` at `strength=1` and `classic` at `strength=0`.
4. Measure:
   - per-frame GPU time for `off` vs `classic`; `deltaGpuMs = classic - off` (single pass);
   - total `preRender` time separately, for the later runtime budget;
   - zero-residual max/mean LSB at strength 0;
   - visual deltas on text, dark gradients, saturated color, motion.
5. Gate:
   - `deltaGpuMs < 1.5 ms` at 1080p, median of 5 runs;
   - zero-residual ≤1 LSB;
   - no text softness/shift on the fixture;
   - if any gate fails, stop and revise before Task 5.

Acceptance:

- probe report has measured numbers, not estimates;
- `off`/`classic` comparison is reproducible from the same command;
- no runtime change in this task.

Fixture status (2026-12-02): `.research/20261202-1410-true-sr/probe-input` contains two 1920x1080
8-bit biplanar frames; Gate 0 has four 16-bit PGM sequences. A 4K clean master and a low-latency
HEVC round-trip still have to be produced. Gate 0 frames are for visual confirmation, not
synthetic ground-truth scoring.

## Task 5 — Renderer integration, HDR bypass, and non-oscillating fallback

Purpose: connect the validated shader without introducing HDR work or a fallback loop.

Status (2026-12-02): blocked by Task 4's `deltaGpuMs` and zero-residual results.
`RestorationBudgetPolicy.swift` does not exist yet.

Files:

- `Sources/PS5Stream/Renderer.swift`.
- `Sources/FramePlanning/RestorationBudgetPolicy.swift` (new, pure policy; no Metal/AppKit).
- `Tests/FramePlanningTests/RestorationBudgetPolicyTests.swift` (new).

Implementation:

1. Resolve `RestorationMode` only for SDR; HDR uses `off` and existing path.
2. Pass `restorationMode` and `restorationStrength` through `ClearUniforms` only when `cleaned`.
3. `RestorationBudgetPolicy`:
   - `observe(totalGpuMs: Double, budgetMs: Double)` counts consecutive over-budget frames;
   - after 3, enter `.degradedLocked` and never auto-recover;
   - `reset()` only on user mode change or stream reconnect;
   - no recovery based on off-state GPU time (that is the oscillation trap).
4. Runtime budget is the **whole `preRender` budget** (16.7 ms at 60 Hz source), not the A single-pass budget;
   A's 1.5 ms is measured in Task 4. Use `gpuStartTime/gpuEndTime` of the whole command buffer.
5. Keep the 60 Hz restoration / 120 Hz display cache; do not add a display-link-driven restoration pass.
6. Tests:
   - 3 over-budget -> locked; 100 subsequent good frames -> still locked;
   - reset re-enables;
   - exactly 2 over-budget does not lock;
   - no recovery transition exists.

Acceptance:

- HDR never receives restoration uniforms;
- fallback cannot oscillate in a test;
- 120 Hz frame-generation mode does not double restoration work;
- no new main-thread wait.

## Task 6 — Gate A live acceptance

Run SDR only, with HDR disabled:

- 30-frame sequence for sharp HUD/text, dark gradient, saturated UI, motion;
- modes `Off`, `Classic`; `legacyClear` offline only;
- test 60 Hz VSync and 120 Hz Frame generation;
- inspect 1:1 and 2x for ringing, chroma bleed, text softness/shift, 30-frame flicker;
- verify fallback logs and no HDR path change;
- record FPS/latency before/after; do not accept a mode that cannot sustain the source cadence.

Human acceptance: this gate requires a real console session and a visual judgment of text
softness/shift, 30-frame flicker, and cadence. Unit tests and the offline probe cannot substitute.

Gate A passes only if:

- text is not softer or shifted;
- no new 30-frame flicker;
- artifact reduction is visible on the Gate 0 fixtures;
- `Classic` keeps source cadence in both 60 Hz and 120 Hz modes;
- fallback locks instead of oscillating;
- HDR output is unchanged.

If Gate A fails, keep `Classic` unavailable/default off and return to Task 3/4; do not paper over with a fixed
strength or disable the check.

## Task 7 — Phase B plan gate

Only after Gate A:

- write `.omp/plans/1080p-restoration-b.md`;
- define the 1x luma residual model, training data, blind multi-QP evaluation, held-out real clips, and Metal/Core ML
  conversion;
- do not add model code to this plan.

## Verification commands

```bash
git diff --check
Tools/check-ai-boundary.sh
swift test --filter FramePacketStatsTests
swift test --filter RestorationModeTests
swift test --filter ShaderCompileTests
swift build --product EnhancementProbe
swift test --filter RestorationBudgetPolicyTests
swift test
Tools/make-app.sh
```

Gate 0 and Gate A require real app runs, not just unit tests. Record exact commands, paths, and observed logs in
`.omp/report/2026-12-02/restoration-a/`.

## Risks and stop conditions

- Gate 0 shows no meaningful blocking/ringing: do not add a deblocking pass; spend budget on chroma/deringing only.
- A single pass exceeds 1.5 ms or total preRender misses budget: stop before Renderer integration.
- Zero-residual fails: fix blend/rounding; do not weaken the ≤1 LSB test.
- Fallback oscillates: the policy is wrong; lock it, do not add more thresholds.
- HDR path changes: revert that part; Phase A is SDR only.
- Any source-time timestamp is labeled `receivedAt`, never `PTS`, unless a real PTS is parsed.
- Activating `classic` before Task 4/5 leaves an unmeasured filter on the live path with no budget
  lock; keep the renderer on the legacy deband path until both land.
- Chroma guidance must sample luma at the chroma sample position; one chroma texel spans two luma
  texels, so a one-texel luma probe misaligns edge protection.

## Delivery discipline

- One logical change per task; no mixed commits.
- Do not commit or push without explicit current-turn authorization.
- Keep research artifacts in `.omp/report`/`.research`, not in runtime sources.
- Update `memory-bank/activeContext.md`, the task status table, and the relevant domain in the same
  round as the code or evidence change.
- A checked plan item needs its evidence; do not tick a gate that did not run.
