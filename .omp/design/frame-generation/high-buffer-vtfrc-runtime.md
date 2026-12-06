# Runtime design: high-buffer 120Hz VTFRC mode

Date: 2026-12-04 · Status: STOPPED (2026-12-05) · Branch: `develop`

## Objective

Add an explicit, default-off presentation mode that trades operation latency for a stable 120Hz
cadence by using two Apple `VTFrameRateConversionConfiguration` processors and a bounded playback
buffer. This design covers implementation contracts only; no App code is changed here.

## Hard stop

This design was implemented and then stopped on 2026-12-05. Live pacing and pause protection passed,
but motion judder, ghosting, and banding failed visual acceptance. Runtime code was rolled back to
`a149d3d`. See `.omp/report/renderer-latency/high-buffer-vtfrc-stop.md`.

## Evidence and decisions already made

- `VTFRC quality` 2-in-flight sustained `14.59–14.61 ms/frame` over two 3000-frame runs;
  `normal` sustained `12.23–12.24 ms/frame`. Offline evidence:
  `.omp/report/renderer-latency/high-buffer-vt-frc.md`.
- LLFI is rejected for this mode: its sustained gate was unstable `12.68–21.49 ms/frame`.
- The probe used `.sequential`. Per lane, submissions are still in presentation order:
  lane A sees `(F0,F1) -> (F2,F3)`, lane B sees `(F1,F2) -> (F3,F4)`.
- Controlled 1000-frame comparison: `sequential` `14.50–14.53 ms/frame`, `random`
  `15.26–15.45 ms/frame`, `sequentialUnchanged` `0.01 ms/frame` and therefore not valid work.
  Runtime uses `.sequential`; `random` is reserved for the first submission after a
  discontinuity; `sequentialUnchanged` is forbidden.
- Decision: **V1 includes audio delay**. A mode that knowingly adds 80–140 ms of video delay must
  delay audio in the same release; otherwise it is not usable for gameplay.
- Decision: **commit the existing Phase 0 + probe artifacts before runtime implementation**.

## Affected runtime files

- `Sources/FramePlanning/StreamMode.swift`: add `.highBuffer120`.
- `Sources/FramePlanning/OutputResolution.swift`, `SettingsMigration.swift`: persistence and legacy
  boolean compatibility.
- `Sources/PS5Stream/SettingsPanel.swift`: add selector option and explanatory note.
- `Sources/PS5Stream/Renderer.swift`: mode activation, VTFRC producers, playback queue, phase lock,
  HUD/telemetry mode line, budget fallback.
- `Sources/PS5Stream/FrameInterpolator.swift`: keep LLFI for the existing 60→120 mode; either add a
  separate VTFRC producer class or generalize with a provider enum. Do not change LLFI behavior.
- `Sources/PS5Stream/AudioPlayer.swift`: add target audio delay and delayed scheduling.
- `Sources/PS5Stream/Stage0Trace.swift`, `main.swift`: optional opt-in trace for the new mode.
- `Tests/FramePlanningTests`: mode, policy, queue, and audio delay tests.

## Pipeline

1. Decode 60Hz SDR 1080p `420v` as today.
2. Convert each source frame to VTFRC's `RGhA` (`kCVPixelFormatType_64RGBAHalf`) with
   `VTPixelTransferSession`. Measured offline cost: p50 `0.196 ms`, p95 `0.490 ms`.
3. Two VTFRC processors alternate pairs. Each submission asks for one interpolation phase `0.5`.
4. Each completed pair is `(T(n+0.5), F(n+1))`. Producers tag each result with `pairIndex`,
   source PTS, next PTS, and interpolation PTS.
5. A playback queue reorders by `pairIndex`, never by completion order, and feeds a 120Hz consumer.
6. Present `RGhA` directly through `CVMetalTextureCache` as `.rgba16Float`. Do not convert back to
   `420v`.
7. On mode change, disconnect, format change, seek, or processor restart, reset pair indices and
   submit the first frame with `.random`; then return to `.sequential`.

## Contract 1: submission mode and ordering

- Per-lane steady state uses `.sequential`.
- `.random` is only for the first submission of a fresh session or after discontinuity.
- `.sequentialUnchanged` is never used.
- Each lane owns a monotonic `pairIndex`; the renderer-owned playback queue keys by global
  `pairIndex`. Completion callbacks may arrive out of order; presentation must not.
- If a pair times out or fails, drop that pair atomically and advance to the next contiguous
  `pairIndex`; never show a gap by reordering later pairs first.
- Add tests: alternating lanes produce ordered presentation; a late completion does not outrun an
  earlier pair; first submission after reset is `.random`.

## Contract 2: color and direct Metal path

- VTFRC requires `RGhA`. Source conversion is `420v -> RGhA` only; no `RGhA -> 420v` round trip.
- Offline color probe: limited-range BT.709 `Y=16 -> 0.0`, `Y=235 -> 1.00391`, `Y=128 -> 0.51367`.
  Treat VTFRC input/output as full-range display-referred RGB `[0,1]`, not linear light.
- Attach BT.709 matrix, transfer, primaries, and full-range on both source and destination buffers.
- Add a dedicated SDR present shader that samples `.rgba16Float` RGhA directly and writes display
  values with the existing final dither. Do **not** apply `copyfragSDR`'s inverse transfer to FRC
  output, because that would double-apply the transfer function.
- V1 is **SDR only**. HDR `x420` is rejected before mode activation and falls back to
  `frameGeneration` or `lowLatency`.
- Memory cap: one RGhA 1080p frame is about `16.6 MB`. Hard cap `18` RGhA buffers total
  (about `300 MB`): two lanes × three source buffers, two lanes × three destination buffers, and
  six presentation-owned buffers. Exceeding the cap is a configuration error, not a dynamic
  expansion.
- Restoration order: V1 high-buffer mode bypasses `Classic` and `Clamped CAS` because those passes
  consume `420v`/linear-light intermediate textures. The RGhA playback path is intentionally a
  separate pipeline. A later version may add an RGhA-domain classic pass after the throughput gate
  is proven.

## Contract 3: quality tiers and fallback

- Selector value: `High buffer 120Hz (VTFRC)`.
- Default tier inside the mode: `normal` (`12.23 ms` offline) for safety margin.
- Optional tier: `quality` (`14.60 ms` offline). It is explicitly labeled as high quality and
  higher risk.
- Budget watchdog works in two steps: `quality -> normal`, then `normal -> 60Hz lowLatency`.
- The watchdog uses a rolling window of at least 120 pair completions. A single outlier must not
  lock the mode; repeated misses or sustained pair latency above `16.67 ms` trigger a step down.
- Lock state is sticky for at least 5 seconds to avoid oscillation, matching the Phase A lesson.
- HUD/telemetry shows `high-buffer normal`, `high-buffer quality`, or `high-buffer normal→low` for
  one lock interval.

## Contract 4: buffer units and drift control

- Buffer depth is defined in **120Hz display frames**: nominal `8` frames (`66.7 ms`), low water
  `4`, high water `12`. This is 4–6 source pairs, not 4–6 display frames.
- The first pair is not presented until at least `8` output frames are ready, unless the mode is
  being torn down.
- Low water: repeat the most recent real frame for one 8.33 ms beat to buy time.
- High water: from the oldest pair, skip the interpolated frame and present only its real frame,
  shedding one 8.33 ms beat. Never flush the whole queue.
- On reconnect or mode change, discard all old pairs and restart priming.
- Clock drift test: 15 minutes at 120Hz with no cumulative underrun or overflow; water level stays
  within `[4, 12]` for at least 99% of steady-state frames.

## Contract 5: audio/video synchronization

- V1 adds a target delay to `AudioPlayer`.
- Nominal video delay is measured from first pair submission to first presentation. Initial target:
  `100 ms`; HUD shows `AV +100 ms` in the high-buffer mode.
- PCM is copied on libchiaki's audio thread as today. `engineQueue` schedules buffers at
  `node.playerTime + targetDelay`, with a bounded ring and completion-based release.
- When entering high-buffer mode, flush already-scheduled audio before applying the delay.
  When leaving, flush delayed audio and return target to `0`.
- Audio delay changes follow the selected tier and are not driven frame by frame by water level;
  water-level corrections stay below one 8.33 ms beat and are therefore acceptable for V1.
- Tests cover: delay applied only in high-buffer mode, flush on transition, bounded ring, and no
  real-time-thread AVAudioEngine lifecycle calls.

## Contract 6: presentation and validation

- V1 uses `CAMetalDisplayLink` with `targetPresentationTimestamp` for this mode only. Existing
  modes keep `CADisplayLink`.
- If `CAMetalDisplayLink` is unavailable, the selector is hidden and high-buffer mode does not
  activate; no silent fallback to unstable presentation.
- Gate: at least 95% of adjacent `presentedTime` deltas are `8.33 ms ± 1.0 ms` in a normal window.
- Add a real-console fixture with fast-moving 3D background plus static HUD text before visual
  acceptance. Existing four scenes do not cover that failure mode.
- Visual acceptance compares `Off`, `Classic + CAS`, and `High buffer VTFRC quality` at 1:1 crops
  and half-speed video; require no HUD tearing, no double image, and no visible boiling.
- Run at least 15 minutes on console; report pair p50/p95, present p50/p95, water level, audio
  delay, fallback count, and memory high-water.

## Repository boundary and commit plan

Before runtime code is written, commit the existing work in two local commits:

1. Non-AI Phase 0 instrumentation: `Sources/`, `Tests/`, `.gitignore`, and any required build files.
2. AI-only research artifacts: `.omp/` and `memory-bank/`.

No `master` change, no push, and no commit without explicit user authorization in that turn.
Run `.omp/tools/check-ai-boundary.sh` before and after those commits. This design document stays
AI-only and belongs to the second commit.

## Success criteria

- All six contracts are implemented with focused tests.
- `swift build`, `swift test`, `check-ai-boundary.sh`, and `git diff --check` pass.
- Real console reaches the presentation, audio, memory, and visual gates above.
- No behavior change to `VSync 60`, `Low latency`, or existing 60→120 frame generation.
