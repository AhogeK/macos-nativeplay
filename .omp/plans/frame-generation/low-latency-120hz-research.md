# Plan: Low-latency 120 Hz frame-generation research

Date: 2026-12-04 · Status: in-progress · Branch: `develop`

## Objective

Determine the real input-to-photon budget for the 60 Hz source / 120 Hz display path, identify
software queue waste, then rewrite the frame-generation scheduler only if the measured gain is real.
This plan reviews the attached Phase 0–4 proposal and turns it into an evidence-bound contract.
No product code is changed by this review.

## Physics correction

The attached plan states that bidirectional interpolation must delay each real frame by one full
60 Hz source period: `16.67 ms + Tfg`. That is true only for the schedule
`F(n) -> F(n+0.5) -> F(n+1)` built from `F(n)` and future `F(n+1)`.

The current API and implementation use the lower-latency schedule
`T(n-0.5) = interpolate(F(n-1), F(n))`, then enqueue `[T(n-0.5), F(n)]` on two display beats.
See `Sources/PS5Stream/FrameInterpolator.swift` (`previousFrame`, `sourceFrame`,
`interpolationPhase: [0.5]`) and `Renderer.enqueueInterpolated`. Under this schedule the real frame
owes **one 120 Hz display beat**, not one source period:

```text
F(n) decoded at t
  + Tfg + queue/present alignment -> T(n-0.5) shown
  + 8.33 ms                       -> F(n) shown
```

The correct latency gate for the product path is therefore `8.33 ms + Tfg + <= 4 ms` scheduling
margin, not `16.67 ms + Tfg + 4 ms`. Keep the `16.67 ms` number only for the alternative
future-pair prototype.

## Decisions on the three prerequisites

1. **Glass-to-glass:** Phase 0 uses software timestamps only. The existing `Stage0Trace` already
   records the required segment pairs. A 240 fps phone recording is not required now; reserve it
   for final arbitration if software timing and user perception disagree. I will read logs; the
   user does not need to film at this stage.
2. **Target window:** primary target is the ordinary window. Observed geometry is `2056x1290`
   points, `backing=2.00`, with the settings panel and menu reachable. Fullscreen / Direct-to-
   Display is a Phase 3 comparison arm, not the baseline architecture target.
3. **Interpolation:** keep bidirectional interpolation as the main product path, with the corrected
   one-beat floor. Run the extrapolation probe offline on the existing 30-frame PS5 sequences
   because it is cheap and directly tests whether buying back `8.33 ms` is visually viable. Do not
   wire extrapolation into the app from this probe.

## What already exists

Do not rebuild Phase 0 from zero. Current sources already contain most of the proposed harness:

- `Sources/PS5Stream/Stage0Trace.swift`: `inputSend`, receive gap, decode-to-pre-render,
  ready wait, display-link callback lag, wake, dispatch, drawable wait, pre/present encode,
  GPU, GPU-to-present, commit-to-present, present-commit-to-present, signed `presentLead`,
  and total decode-to-present. It also writes stall snapshots.
- `Sources/PS5Stream/HEVCDecoder.swift`: `kVTDecompressionPropertyKey_RealTime = true`,
  synchronous output callback, packet NAL/IRAP/IDR stats, and token-bound frame handoff.
- `Sources/FramePlanning/FrameGenerationPlan.swift`: refresh gate, scene-cut and static bypass,
  real-only output count, `queueLimit(8 vs 3)`, and 120 Hz beat allowance.
- `Sources/PS5Stream/FrameInterpolator.swift`: real `VTLowLatencyFrameInterpolationConfiguration`,
  previous/current pair, `numberOfInterpolatedFrames = 1`, SDR and HDR proxy paths, and latency log.
- `Sources/PS5Stream/Renderer.swift`: `CADisplayLink`, `preferredFrameRateRange`,
  separate pre-render/render/present queues, drawable presented handler, and HUD telemetry.

Recent local log (`~/Library/Logs/PS5Stream.log`) already shows the black-hole shape in
frame-generation mode: decode-to-pre-render about `38.4–38.7 ms`, ready wait about `15.7–15.8 ms`,
commit-to-present about `31.9–32.0 ms`, total about `70.5 ms` p50, with `fi: interpolated` entries
between `18.66 ms` and `51.60 ms`. Those `fi:` samples are SDR: every sampled line says
`hdr 0`, and the surrounding HUD says `native 1080p60 SDR`. The specific 18.66–51.60 ms group is
at 08:23–08:24; the 08:40 stage0 lines are the same SDR mode. These are baseline observations, not
proof of root cause; record build and exact mode before using them as a gate.

## Pipeline and queue map

```text
GameController/raw HID -> Input handlers -> 250 Hz main timer -> client.send -> chiaki/UDP
  -> video callback -> DecodeInbox (capacity 24) -> decodeQueue -> VT decode callback
  -> FrameInterpolator (own userInitiated queue, busy/queuedFrame)
  -> Renderer.pending (limit 8 FG / 3 normal)
  -> preRenderQueue (in-flight 2, ready depth 2 FG / 1 normal)
  -> renderQueue or presentQueue (in-flight 3)
  -> CAMetalLayer (maximumDrawableCount 3) -> presented handler
```

Hidden queue sites to instrument before changing architecture:

- HID event timestamp to UDP send. `Stage0Trace.inputSend` currently times only `client.send`.
- Decode job enqueue/dequeue wait inside `DecodeInbox`; receive-to-decode is not isolated today.
- VT submit-to-callback and FI pair enqueue lag; current `fi:` log times the VT call only.
- Pending/ready/preRender/present queue occupancy and per-frame age, not only peak count.
- Separate real-frame and generated-frame latency; never average them into one HUD number.

## Revised phases

### Phase 0: extend existing instrumentation, then measure

Four measurement hazards are fixed before any baseline run:

1. **FI format and contention:** every FI timing record carries source format (`420v` or HDR proxy),
   HDR flag, and pre-render/render/present in-flight counts at callback time. Run a 30 s isolated
   VT benchmark before queue analysis to classify whether `Tfg > 16.67 ms` is pure compute or
   contention. The 18.66–51.60 ms historical samples are SDR, so do not pre-blame HDR proxy.
2. **Cadence sanity first:** report p10/p50/p95 of adjacent valid `presentedTime` gaps in the
   Renderer's once-per-second telemetry. If the ordinary window shows `16.67 ms` rather than
   `8.33 ms`, fix that measurement configuration or record ProMotion downshift before interpreting
   `commit→present` as queue delay.
3. **No I/O in hot callbacks:** per-frame JSONL export uses a preallocated bounded ring and a
   low-QoS background batch writer. Never format strings or write files in decode, pre-render,
   render, or presented handlers.
4. **Tfg gate:** Phase 4 adds `Tfg p95 < 8.33 ms` as the target and `< 12 ms` as the hard red line.
   The total-delay formula is explicitly the net increase of 120 Hz FG over 60 Hz Low latency in
   the `decode→presentedTime` segment, excluding network RTT and console render time.

Steps:

1. Record exact build, mode (Low latency vs VSync+FG), output resolution, refresh rate, HDR/SDR,
   window/fullscreen, source rate, and network bitrate.
2. Add missing timestamps: HID event, DecodeInbox enqueue/dequeue, VT submit callback, FI pair
   enqueue, preRender dequeue, render dequeue, drawable request/acquire/commit/present.
3. Export 10-minute per-frame JSONL, not only rolling HUD summaries. Include queue occupancy and
   unique frame tokens so packet/frame pairing cannot drift.
4. Produce a waterfall with p10/p50/p95/p99 per segment and separate real/generated arms.
5. Baseline both ordinary window and fullscreen; do not change presentation settings yet.

Exit gate: every software segment has a timestamp pair, presented handler validity is known, and the
dominant queues are identified with a numeric p95. If `presentedTime` fallbacks occur, the run is
invalid for latency claims.

### Phase 1: 60 Hz zero-waste base

1. Input: move event timestamping into GameController handler and raw HID callback; keep the
   250 Hz coalescing only for analog/motion if measurement shows button edges are already prompt.
2. Network: measure DecodeInbox wait before changing capacity. Do not drop arbitrary P-frame units
   mid-GOP; preserve the existing keyframe-aware overflow policy.
3. Decode: RealTime is already enabled and no async flag is used. Verify with packet stats that
   low-latency streams carry no B-frame reorder; do not add a reorder buffer.
4. Decoded frames: research single-slot drop-to-latest after decode. Compressed units and decoded
   frames are different domains; only the decoded side can be naively overwritten.
5. Clock drift: sample source arrival vs display target for 10 minutes and record beat frequency.

Exit gate: a 60 Hz Low-latency run with no queue growth, valid presented timestamps, and a measured
input-to-photon waterfall. No claim that FIFO removal helps without a measured wait reduction.

### Phase 2: 120 Hz scheduler

1. Benchmark the existing VT configuration by exact source attributes and format: SDR `420v`,
   HDR proxy path, warmup, `p50/p95`, and first-pair latency. Current logs already show many pairs
   over `16.67 ms`; determine whether VT compute or queueing dominates.
2. Make `[interpolated, real]` an atomic pair in `pending`, `ready`, and drop paths. A late pair
   must be replaced as a unit; never let a real frame from one generation pair with a midpoint
   from another.
3. Start FI immediately on decoded frame arrival, as today. Prove with timestamps that it does not
   wait for `displayLinkTick`; remove any discovered wait.
4. Phase-lock source arrival to display target using a sliding window, but preserve uniform 8.33 ms
   output spacing. A phase correction must never duplicate or skip a source frame silently.
5. Run the offline extrapolation probe on existing 30-frame clips. Accept it only if it visibly
   beats bidirectional interpolation without unacceptable disocclusion artifacts.

### Phase 3: presentation

1. A/B `CADisplayLink` against `CAMetalDisplayLink` using Apple's `targetPresentationTimestamp`,
   `targetTimestamp`, delegate-supplied drawable, and `preferredFrameLatency`.
2. A/B `maximumDrawableCount` 2 vs 3, including `noDrawable`, dropped frames, and judged latency.
3. A/B ordinary window vs fullscreen/Direct-to-Display. Keep settings usable in the window arm.
4. Confirm HDR/EDR and native drawable size do not add a compositor frame. No fixed 1440p/4K
   intermediate texture is introduced.

### Phase 4: rewrite gate

| Latency | 120 Hz FG net increase over 60 Hz Low latency in `decode→presentedTime`:
  `<= 8.33 ms + measured Tfg p50 + 4 ms`; no 10-minute drift. |
| Tfg budget | `Tfg p95 < 8.33 ms` target; `< 12 ms` hard red line. Above the hard line,
  fix VT compute or format before touching scheduler queues. |

## Out of scope

- AI perceptual enhancement, fixed-resolution super-resolution, or image-quality work.
- Reintroducing the rejected 720p VT path without a new measured contract.
- Changing chiaki-ng internals, FEC timeout knobs, or the network protocol.
- Committing or pushing any code from this review.

## Phase 0 instrumentation delivered

Build 96 added bounded JSONL export, per-frame identity/format/queue depth/waterfall timestamps,
HID→send, decode inbox wait, VT decode, FI timing/contention/pair enqueue, and valid
`presentedTime` p10/p50/p95. Historical high `fi` samples are SDR. Handoff:
`.omp/report/renderer-latency/low-latency-phase0-instrumentation.md`. Baseline collection is now the gate;
no rendering architecture or presentation policy changed. The first live run exposed a duplicate
non-recursive lock in `enqueue`; it was removed and the rebuilt binary presented continuously.

## Phase 0 baseline result

Three deterministic 90 s runs were collected with fixed settings: SDR `420v`, Native,
restoration off, CAS 0. Window VSync+FG has `present gap p50 8.34 ms` but `FI p95 24.08 ms`;
window Low latency has `decoded→present p50 2.84 ms`; fullscreen VSync+FG reduces
`GPU→present p50` to `7.72 ms` but has `present gap p50 16.66 ms`. FI missed the `< 12 ms`
hard line even uncontended, so the next gate is VT compute/source-format investigation, not a
scheduler rewrite. Startup fallbacks keep all full runs below the strict gate; clean interiors
are diagnostic. Details: `.omp/report/renderer-latency/low-latency-phase0-instrumentation.md`.
