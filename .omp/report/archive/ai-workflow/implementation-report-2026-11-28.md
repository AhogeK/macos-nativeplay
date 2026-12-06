# Implementation Report: Fixed 60→120 Frame Generation

Date: 2026-11-28 · Status: expert-review fixes implemented; live HUD and thermal validation pending

## 1. Scope

Repository: `/Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay`.

Baseline: pushed commit `e906796 Finish frame-generation scheduling and transport offload`. This report describes the uncommitted working tree on top of that commit after expert review.

Product requirement:

> The PS5 transport is always 1080p60. The app cannot know the game's internal frame rate. Frame generation must never be disabled based on display refresh: a 60 Hz display may still be showing a 30 fps game and can benefit from an inserted in-between.

Current behavior:

- The first copy of a picture requests a 0.5-phase in-between.
- The duplicate copy in a 30 fps game is dropped.
- A still scene duplicates its real frame without VT.
- A 60 fps source on a 120 Hz display produces 120 fps.
- A 30 fps game on either 60 Hz or 120 Hz produces 60 fps with evenly spaced in-betweens, avoiding the earlier 3:1 stepping artifact.
The separate picture-quality objective — a detail-restoring neural super-resolution mode comparable to DLSS — is not solved by this change.

## 2. Current change inventory

Modified files relative to `e906796`:

- `README.md`
- `Sources/FramePlanning/FrameGenerationPlan.swift`
- `Sources/FramePlanning/FramePlacement.swift`
- `Sources/FramePlanning/PresentationGate.swift`
- `Sources/PS5Stream/FrameCadence.swift`
- `Sources/PS5Stream/FrameInterpolator.swift`
- `Sources/PS5Stream/Renderer.swift`
- `Sources/PS5Stream/SettingsPanel.swift`
- `Sources/PS5Stream/main.swift`
- `Tests/FramePlanningTests/FrameGenerationDropSimulationTests.swift`
- `Tests/FramePlanningTests/FrameGenerationPlanTests.swift`

New files:

- `Sources/FramePlanning/SceneClassification.swift`
- `Tests/FramePlanningTests/SceneClassificationTests.swift`
- `docs/superpowers/plans/2026-11-28-fixed-60-to-120.md`
- `docs/implementation-report-2026-11-28.md`

`.swiftpm/` is local SwiftPM state and is not part of the product change.

## 3. Architecture

```mermaid
flowchart LR
    A[PS5 / test clip] --> B[chiaki-ng transport<br/>FEC + input]
    B --> C[Decode inbox<br/>bounded queue]
    C --> D[HEVCDecoder<br/>VideoToolbox]
    D --> E[RenderView.submit]
    E --> F[FrameCadence<br/>repeat/still metadata]
    F --> G[FrameGenerationPlan<br/>fixed 60→120]
    G --> H[FrameInterpolator<br/>one VT pair + one mailbox]
    H --> I[Render queue<br/>generated then real]
    I --> J[CADisplayLink<br/>target-timestamp gate]
    J --> K[Metal scaling / grading / deband]
    K --> L[Drawable / WindowServer]
    B --> M[Discontinuity]
    C --> M
    M --> H
```

Build layout from `Package.swift`:

- `FramePlanning`: pure Swift decision components with no AppKit/Metal dependency.
- `CPS5`: C bridge to chiaki-ng.
- `PS5Stream`: executable, depends on `CPS5` and `FramePlanning`.
- `FramePlanningTests`: Swift Testing suite for the pure layer.

## 4. Receive and decode path

### 4.1 C boundary

`Sources/CPS5/include/ps5.h:38-41` defines:

```c
typedef bool (*PSVideoCallback)(const uint8_t *buf, size_t size,
                                int32_t frames_lost, bool recovered, void *user);
```

`Sources/CPS5/ps5.c:123-126` forwards the Annex-B access unit, lost-frame count, recovered flag, and opaque user pointer to the Swift callback. `Sources/CPS5/ps5.c:299-300` registers that callback with `chiaki_session_set_video_sample_cb`.

The callback returns `false` when Swift asks for a keyframe after an asynchronous decode failure. libchiaki treats that as a failed sample and does not add it as a reference.

### 4.2 Swift callback and decode inbox

`StreamClient.swift`:

- `DecodeJob` holds copied `Data`, `framesLost`, and `recovered`.
- `decodeInbox` has capacity 8.
- `decodeQueue` is a serial `PS5Stream.decode` queue.
- `logQueue` is a serial utility queue.
- The chiaki callback copies C bytes, enqueues one `DecodeJob`, updates lock-protected metrics, and returns `!consumeIDRRequest()`.
- The decode worker dequeues one job at a time and calls `process`.

The measured callback time covers byte copy, enqueue, and metrics, not decode. Metrics are exposed as `videoCallbackMaxMs` and `videoCallbackP95Ms`.

### 4.3 Decode

`HEVCDecoder.swift`:

- Parses Annex-B NAL units.
- Rebuilds the VT session on VPS/SPS/PPS changes.
- Uses a Metal-compatible VT session with a real-time decode property.
- Calls `VTDecompressionSessionDecodeFrame` synchronously on `decodeQueue`; the callback runs before the call returns.
- Emits `onFrame(image, decodedAt)` for decoded pictures.
- Emits `onDiscontinuity(reason)` for parameter changes, missing session, sample setup failures, decode errors, and decode status errors.

### 4.4 Wiring

`main.swift` wires:

- `decoder.onFrame` → `view.submit(pb, decodeAt:)`
- `decoder.onDiscontinuity` → `view.noteDecoderDiscontinuity(reason)`
- `client.onDiscontinuity` → `view.noteDecoderDiscontinuity(reason)`

`FileSource` feeds local test clips through the same renderer; it polls `AVPlayerItemVideoOutput` at 240 Hz and can emit delayed picture pairs with `PS5STREAM_BURST=1`.

### 4.5 Logging and FEC

`BackgroundLogWriter`:

- Capacity 256 lines.
- Coalesces `Missing unit` messages to one line per second.
- Prints batches on `PS5Stream.log`, keeping chiaki text off the receive callback.

`shouldSignalDiscontinuity(framesLost:recovered:)` returns true only when `framesLost > 0`. A recovered reference with zero lost frames does not invalidate interpolation endpoints.

`process` evaluates FEC state before decode and fires `onDiscontinuity` only for real FEC loss or decode failure.

## 5. Frame planning and generation

### 5.1 Fixed-mode planner

`Sources/FramePlanning/FrameGenerationPlan.swift`:

```swift
public enum FrameGenerationMode { case off, fps120 }

public enum Decision { case drop, real, duplicate, generated(Float) }

public mutating func decide(repeatFrame: Bool, stillScene: Bool,
                            mode: FrameGenerationMode,
                            canGenerate: Bool) -> Decision {
    lastCreditSkip = false
    guard mode == .fps120 else { return .real }
    if stillScene { return canGenerate ? .duplicate : .real }
    if repeatFrame { return .drop }
    return canGenerate ? .generated(0.5) : .real
}
```

`canGenerate` means the explicit generation mode is enabled. The planner contains no game-FPS, wall-clock, display-refresh, or source-rate inference. VT health is applied by `FramePlacement`. A still duplicate is a real-frame copy and must survive VT cooldown.

The first copy of a picture generates; its duplicate is dropped. This is the repeat-aware behavior that lets a 30 fps game in a 60 fps transport improve on any display.

### 5.2 Product behavior on 30 fps games

For a 30 fps game encoded as `A,A,B,B`, the planner generates on the first copy and drops the duplicate. Output is `A→B in-between` plus `B` every 33.3 ms: 60 fps with evenly spaced in-betweens, on both 60 Hz and 120 Hz displays. The earlier 3:1 stepping came from generating on every duplicate and is no longer present. A true 60 fps source on a 120 Hz display generates every transport picture and reaches 120 fps.


### 5.3 Still-scene duplication without VT

Expert review rejected VT work on identical pictures because VT was near its 16.67 ms source budget and GPU was near the 8.33 ms 120 Hz budget.

Current behavior:

1. A still scene releases any active pair and mailbox frame in order.
2. `FrameGenerationPlan.decide` returns `.duplicate` when the display supports a second beat.
3. `FrameInterpolator.push` emits the same real `CVPixelBuffer` twice with `generated: false`.
4. No VT session, model input, or output buffer is created for the duplicate.

TDD coverage:

- `stillSceneDuplicatesRealWithoutVTToHold120Output`
- `stillDuplicateDoesNotDependOnVTModelReadiness`

### 5.4 Placement policy

`FramePlacement.swift`:

1. `.drop` → `.drop`.
2. `waitingFull && pairActive` → `.expirePairHoldNewest`.
3. `pairActive` → `.holdInSlot`.
4. `.generated` with ready model → `.startGeneration`; otherwise `.passThrough`.
5. `.duplicate` and everything else → `.passThrough`.

This is the single decision point that prevents the old A-bucket double-kill: a newer picture arriving while VT is running is parked in the one-slot mailbox instead of expiring the active pair and then being skipped itself.

### 5.5 One-pair scheduler, mailbox, and real-frame preservation

`FrameInterpolator.swift` replaces the old global token queue with:

- one `inFlightPair`
- one `mailbox`
- `FramePairScheduler` identity/epoch handling
- `workQueue` for state
- `vtQueue` for `processor.process`
- `deadlineQueue` for deadline/lost timers

Expert review flagged `.expirePairHoldNewest` as a possible silent real-frame loss. The path was audited and hardened with explicit ordering:

1. expire the active pair and emit `real_N`;
2. flush the mailbox and emit old `real_{N+1}`;
3. park only the newest `real_{N+2}`.

The mailbox overwrite therefore never silently consumes a real frame.

### 5.6 VT submission

`submitGeneration`:

- SDR 8-bit input passes through `modelInput` unchanged; `to8bit` returns the original buffer. No redundant full-frame copy exists in the SDR path.
- HDR10 10-bit input is dithered to 8-bit for the VT pool; this remains an HDR concern.
- Uses the stored previous real frame, never a generated frame, as the previous endpoint.
- Sets `previous = input` immediately after submission.
- Uses PTS timestamps at 240 timescale with interpolation phase `[0.5]`.
- Creates a `PendingPair` holding real frame, generated output, VT frame objects, parameters, and emit closures so buffers remain alive until callback.
- Schedules a 20 ms soft deadline and a 300 ms lost-callback cleanup.
- VT execution happens on `vtQueue`.

The deadline was tightened from 28 ms to 20 ms after expert review. If steady VT execution exceeds 16.67 ms, no deadline can make 60→120 sustainable; the remedy is reducing work, lowering resolution, or accepting pass-through.

`resolve` emits generated then real only if the pair is still valid. A stale epoch emits only the real frame. `resolveDeadline` releases the real frame and counts a soft late. `resolveLost` rebuilds the session and enters a hard-failure cooldown.

### 5.7 Cooldown

`GenerationCooldown.swift`:

- Soft deadline misses do not stop generation.
- Hard VT failures use a 2 s cooldown.
- After cooldown, two normal arrivals are required before generation resumes.
- `noteSuccess()` clears the consecutive-late streak.

This prevents a few late frames from oscillating the output between 120 and 60.

### 5.8 Cadence and discontinuity

`FrameCadence` supplies repeat/still metadata only; it no longer toggles generation. `SceneClassification.swift` defines a still scene only after three consecutive repeated pictures, avoiding false static classification for normal 30 fps-in-60 fps pairs.

`noteDecoderDiscontinuity(reason)` calls `cadence.resetReference()` and `interpolator.noteDiscontinuity(reason)`. `resetReference()` clears only comparison endpoints, preserving mode/session. `FrameInterpolator.noteDiscontinuity` invalidates current work, increments epoch, flushes the mailbox, clears endpoints, resets the planner, and treats the next real frame as a recovery prime. Repeated notices during recovery are coalesced.

Source gaps >100 ms use the same local discontinuity path.

## 6. Rendering and presentation

### 6.1 Modes and generation gate

`Renderer.swift`:

- `InterpolationMode` is `.off` or `.fps120`. Raw CLI value remains `"60"`; legacy `"90"`/`"120"` map to `.fps120`.
- `I` toggles Native ↔ generated mode.
- `.fps120` is unavailable in Cool/battery/low-power mode.
- Generation is never disabled based on display refresh. A 60 Hz display still submits VT because the underlying game may be 30 fps and benefits from an inserted in-between.

Queue limits:

- non-interpolating: 1
- buffered: 6
- `.fps120`: 4, two complete generated/real pairs

`enqueue` drops a generated frame before a real frame when the queue is full. Real frames are the anchor.

### 6.2 Display path

`CADisplayLink` is created in `viewDidMoveToWindow`. `displayLinkTick` runs on the main run loop but only records timestamps and wakes `renderQueue`. `startRenderLoop` coalesces wakes and calls `renderFromDisplayLink` on `renderQueue`.

`renderFromDisplayLink`:

- applies `PresentationGate` with `minFrameInterval: duration`; this exposes generated frames on 120 Hz panels and naturally stays at 60 on 60 Hz panels;
- takes one pending frame;
- acquires `nextDrawable()` under `presentLock`;
- commits the gate only after successful rendering.

`CAMetalDisplayLink` is not used. `nextDrawable()` is never called from the main display-link callback.

`PresentationGate.swift` uses only the display link target timestamp, with 4 ms rounding slack. This prevents Metal encoding jitter from stealing the next display beat.

### 6.3 Picture pipeline

`Renderer.swift`:

- `targetSize` maps 1080p to native/1440p/2160p.
- `layerPixelSize` accounts for `backingScaleFactor` and letterbox bars.
- `prepare` creates the output texture and, for `.metalFX`, an `MTLFXSpatialScaler` with SDR perceptual or HDR color processing.

`renderFrame`:

- maps `CVPixelBuffer` planes into Metal textures;
- runs `ArtifactCleaner` before scaling when enabled;
- uses FSRCNNX Neural HQ/Fast when selected and target is at least 2×;
- runs MetalFX, bilinear, or Lanczos as selected;
- applies CAS sharpening after scaling;
- applies optional enhanced look / AI grade;
- supports split-screen compare;
- writes the final picture into the drawable and applies final-pass deband.

The user complaint that Neural HQ “looks like 1080p” is unresolved. The present neural path is a fixed 2× FSRCNNX luma network plus Lanczos; it is not a temporal, motion-vector, detail-restoring DLSS-equivalent system.

### 6.4 Telemetry

The per-second `record` line includes:

- source → content resolution;
- mode and active scaler;
- input/shown/skipped counts;
- GPU ms and latency percentiles;
- queue peak;
- pair arrival gap, real age, generated/real drops;
- present gap, squeeze count, VT percentile;
- generator counters: `uniq_in`, `rep_drop`, `still`, `phase_skip`, `gen_ok`, `hold`, and skip reasons;
- network/FEC/decode counters.

The heartbeat writes `/tmp/ps5stream.heartbeat` every second and reports decode/emit age, link ticks, pending frames, VT in-flight, cooldown/late/hard failures, command-buffer/present counters, and stage failure counters.

`shown` is counted at command-buffer completion, not presented time. Product acceptance should use presented frequency and `present gap` as primary signals. The `squeeze` threshold is now `0.5 × (1000 / maximumFramesPerSecond)`: at 120 Hz an 8.3 ms gap is a normal beat, not a squeeze.

## 7. UI and CLI

`SettingsPanel.swift`:

- Motion popup uses `InterpolationMode.allCases.map(\.displayName)`.
- Popup selection uses enum index, not title matching.
- Status text states `60 fps source, 60→120 frame generation`.
- `motionChanged()` calls `setInterpolation`.

`main.swift`:

- `--interpolate off|60`; `"60"` names the 60 fps transport, not the output rate.
- `--frame-latency` is accepted but prints a deprecation message.
- `I` toggles Native ↔ `60→120`.

README documents repeat-aware generation, the 0.5-phase VT in-between, real-frame duplication for still scenes without VT, and that generation is not disabled by display refresh.

## 8. Tests and verification

Verification after the refresh-independent repeat-aware change:

- `git diff --check`: passed.
- `swift build -c release`: passed; only pre-existing Homebrew linker warnings.
- `swift test --filter FramePlanningTests`: 35 tests in 8 suites passed.
- `Tools/make-app.sh`: built `build/PS5Stream.app`, build 29.

Representative focused tests:

- `explicitModeGeneratesUniqueTransportFramesAndDropsRepeats`
- `thirtyFpsGameInSixtyFpsTransportImprovesOnAnyDisplay`
- `stillSceneDuplicatesRealWithoutVTToHold120Output`
- `stillDuplicateDoesNotDependOnVTModelReadiness`
- `stillToMotionGapAndLateBurstNeverStopRealFrames`
- `throttlesOnTargetClockNotCompletionTime`

Live evidence before the expert-review fixes:

- 16:01:57–16:02:12 with `frame generation 60→120`: `in 118–122 fps`, `shown 118–120 fps`, `present gap 8.3/8.3 ms`, GPU 7.4–8.75 ms, VT ≈15–16 ms, `drop g/r 0/0`, `phase_skip=0`, `gen_ok≈59–61`.
- User feedback: “确实好多了”.

Live evidence that triggered the still-scene correction:

- 16:08:03–16:08:05: `still=60/61`, `gen_ok=0`, `shown=60`, present gap 16.7/25.0 ms.

After the review fixes the app bundle was rebuilt, but live HUD and 5-minute thermal validation remain pending before commit. Deterministic file replay was inconclusive because no decoded frames were taken; that log was deleted and is not evidence.

## 9. Decisions and rationale

| Decision | Rationale |
|---|---|
| Repeat-aware generation | A 30 fps game is carried as duplicated pictures; generating on the first copy and dropping the duplicate produces an even 60 fps output on any display. |
| Still frames duplicate real, no VT | Keeps display cadence without spending VT/GPU budget on identical pictures. |
| Generation never disabled by refresh | A 60 Hz display may still be showing a 30 fps game and benefits from interpolation. |
| Real frame is always the anchor | Generated frames are optional; a late VT result must never block or reorder the real picture. |
| One pair plus one mailbox | Bounded latency; no global token queue can head-block real frames. |
| 20 ms soft deadline | Keeps a slow result from spanning nearly two 16.67 ms source slots; steady VT over budget still requires reducing work. |
| Hard failures only enter cooldown | Sparse soft lates previously caused 30/60 oscillation. |
| Queue limit 4 | Holds two complete generated/real pairs while keeping latency bounded. |
| Refresh-relative squeeze | 8.3 ms is normal at 120 Hz, not a squeezed frame. |
| Bitrate remains 100000 kbps | User confirmed this is intentional. |

## 10. Open items for expert review

1. A 30 fps game should now produce an even 60 fps output on both 60 Hz and 120 Hz displays. Confirm visually.
2. Product acceptance should use presented frequency and `present gap` as primary signals, not `shown`.
3. The 120 Hz deadline is now 20 ms; steady VT over 16.67 ms still means 60→120 is unsustainable without reducing work or accepting pass-through.
4. With three or more frames arriving during one VT call, current behavior emits active real and old mailbox real in order, then parks the newest. Confirm under real bursts.
5. FSRCNNX Neural HQ is a fixed 2× luma network plus Lanczos. True DLSS-like reconstruction needs engine motion vectors/depth and GPU headroom unavailable at 120 Hz. A 60 fps quality mode could evaluate lightweight FP16 spatial SR (ArtCNN/SPAN-tiny/tuned FSRCNNX), Metal or ANE.
6. HDR10 must be separated from deband; verify VT pools stay 10-bit and HDR10 is not implicitly reduced to 8-bit.
7. Keep `CADisplayLink` → `renderQueue`; `CAMetalDisplayLink` caused stalls and `CVDisplayLink` is deprecated.
8. Synchronous VT decode on `decodeQueue` is acceptable because the bounded inbox isolates the chiaki receive callback.
9. Verify GPU cost under 120 Hz; 7.4–8.75 ms leaves almost no 8.33 ms budget. Still-frame duplication no longer invokes VT, but moving frames still render every output frame through the full pipeline.
10. Confirm the 4-frame queue holds two complete pairs under real load without adding visible latency.

## 11. Current status

- Core generation path: implemented with repeat-aware, refresh-independent decisions.
- Reproducible tree-rotation collapse: corrected by removing phase inference.
- 30 fps game on 60 Hz: in-between is inserted on the first copy of each picture; duplicate is dropped.
- Idle still scenes: real frames are duplicated without VT.
- Mailbox overwrite: active real and old mailbox real are emitted before parking the newest frame.
- Receive/log offload and render off main loop: implemented.
- Expert-review fixes: implemented; 35 tests, release build, and app bundle pass.
- Live HUD re-check and 5-minute thermal validation: pending before commit.
- Detail-restoring neural super-resolution: not implemented.
- No commit or push has been made after `e906796`.
