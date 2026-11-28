# Receive And Render Offload Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Keep chiaki/Takion receive callbacks independent of decode, rendering, and blocking log I/O so the 100 Mbps 30→60 path cannot stall both audio and video.

**Architecture:** `video_cb` will only copy compressed bytes into a bounded queue and return. A dedicated serial decode queue will decode frames and submit them to the renderer. A dedicated serial render queue will own `nextDrawable()` and Metal encoding; `CADisplayLink` will only wake it. Chiaki logs will be rate-limited/coalesced on a background writer. Generation state cleanup will be coalesced per discontinuity, and VT latency statistics will separate execution time from deadline misses.

**Tech Stack:** Swift 6, VideoToolbox, CADisplayLink, CAMetalLayer/Metal, C shim around chiaki-ng, Swift Testing.

**Spec:** `docs/expert-handoff-2026-11-28.md` plus the expert attachment in the current user turn.

## Global Constraints

- Bitrate remains `100000 kbps`; do not lower or investigate it as root cause.
- Native/direct chiaki are reported healthy; avoid changes to codec, resolution, or stream setup.
- `video_cb` must be constant-time and must not call VideoToolbox, Renderer, UI, or blocking log I/O.
- `CAMetalDisplayLink` stays removed; final presentation path is `CADisplayLink + nextDrawable()`.
- Main run loop must not call `nextDrawable()` or encode Metal.
- No commit/push unless explicitly requested.

## Review Focus

- Callback latency under FEC bursts: `video_cb` must copy and return, with measured callback duration.
- Queue backpressure: bounded decode inbox must drop oldest compressed frames without growing unbounded.
- Decode failures: asynchronous failure must request IDR on a later callback without blocking the receive thread.
- Hidden/occluded window: presentation must not freeze as it did with `visible=no`; main run loop must stay responsive.
- VT deadline telemetry: callback execution time and deadline misses must not be conflated.

---

### Task 1: Decode and log offload

**Files:**
- Modify: `Sources/CPS5/include/ps5.h`
- Modify: `Sources/CPS5/ps5.c`
- Modify: `Sources/PS5Stream/StreamClient.swift`
- Test: `swift build -c release`

**Interfaces:**
- Consumes: chiaki callbacks from `ps_session_start`.
- Produces: `StreamClient.videoCallbackMaxMs`, `StreamClient.videoCallbackP95Ms`, `StreamClient.logQueueDropped`.

- [ ] **Step 1: Add `recovered` through the C callback typedef**

`PSVideoCallback` becomes:

```c
typedef bool (*PSVideoCallback)(const uint8_t *buf, size_t size,
                                int32_t frames_lost, bool recovered, void *user);
```

`ps5.c` passes `recovered` instead of discarding it.

- [ ] **Step 2: Implement bounded decode inbox in `StreamClient`**

Add a serial `decodeQueue`, `NSCondition`, bounded `[Data]` inbox, `needsIDR`, and worker loop. `video_cb` copies bytes, records callback duration, enqueues/drops oldest, signals worker, and returns `!needsIDR`.

- [ ] **Step 3: Move decode and `onFrame` submission to `decodeQueue`**

The worker calls `decoder.decode(...)` and `decoder.onFrame` off the Takion receive thread. Decode failures set `needsIDR` and emit discontinuity off-thread.

- [ ] **Step 4: Add background log writer**

`PS_EVENT_LOG` no longer calls `print` on the receive thread. Aggregate repeated `Missing unit` messages into one summary per second; all other messages go to a bounded background queue.

- [ ] **Step 5: Verify**

Run: `git diff --check && swift build -c release`
Expected: no errors.

---

### Task 2: Render queue off main run loop

**Files:**
- Modify: `Sources/PS5Stream/Renderer.swift`
- Test: `swift build -c release` and deterministic local playback

**Interfaces:**
- Consumes: decoded frames via `enqueue(...)`.
- Produces: no AppKit main-thread drawable acquisition.

- [ ] **Step 1: Add render pump state**

Add `renderQueue`, `renderWake`, `renderStop`, `renderRequestedAt`. Start worker in init and stop in deinit.

- [ ] **Step 2: Make `displayLinkTick` lightweight**

`displayLinkTick` increments `ticks`, records request time, unlocks, and signals `renderWake`. It must not call `nextDrawable()`.

- [ ] **Step 3: Move gate/pop/drawable/encode to render worker**

The worker performs 60 Hz half-rate gate, pops `pending`, calls `nextDrawable()`, then `renderFrame(...)`.

- [ ] **Step 4: Keep direct probe path unchanged**

`presentProbe == .direct` continues using `directRenderQueue`; render worker ignores it.

- [ ] **Step 5: Verify**

Run: `git diff --check && swift build -c release && Tools/make-app.sh`
Expected: build succeeds.

---

### Task 3: State machine corrections

**Files:**
- Modify: `Sources/FramePlanning/FrameGenerationPlan.swift`
- Modify: `Sources/PS5Stream/FrameCadence.swift`
- Modify: `Sources/PS5Stream/FrameInterpolator.swift`
- Modify: `Sources/PS5Stream/Renderer.swift`
- Modify: tests under `Tests/FramePlanningTests/`
- Test: `swift test --filter FramePlanningTests`

**Interfaces:**
- Consumes: discontinuity notifications from StreamClient/decoder/Renderer.
- Produces: one recovery prime per discontinuity epoch; `vtExecMs` and `vtLateCount` separated.

- [ ] **Step 1: Clear `repeatRun` in `FrameCadence.reset()`**

Reset all cadence state fields.

- [ ] **Step 2: Remove sourceFPS hard gate**

`FrameGenerationPlan.decide` uses `mode == .fps60 && halfRate`; remove `in30Band`. Update tests.

- [ ] **Step 3: Coalesce discontinuity resets**

In `FrameInterpolator`, add `recoveryPriming`/epoch handling so repeated FEC/decode/source-gap notices during the same outage only invalidate once.

- [ ] **Step 4: Separate VT latency telemetry**

Only VT completion records `vtExecMs`. Deadline increments `vtLateCount` and records timeout time separately.

- [ ] **Step 5: Verify**

Run: `swift test --filter FramePlanningTests`
Expected: all tests pass.

---

### Task 4: Remove dead frame-latency setting

**Files:**
- Modify: `Sources/PS5Stream/main.swift`
- Modify: `Sources/PS5Stream/SettingsPanel.swift`
- Modify: `Sources/PS5Stream/Renderer.swift`
- Test: build and deterministic local playback

**Interfaces:**
- Consumes: existing UI/CLI options.
- Produces: no visible no-op Present 1/2 setting.

- [ ] **Step 1: Remove Present 1/2 from settings UI**
- [ ] **Step 2: Keep `--frame-latency` as deprecated no-op that prints a warning**
- [ ] **Step 3: Remove stored `frameLatency` usage from renderer presentation logic**
- [ ] **Step 4: Verify build and local playback**

---

### Task 5: Documentation and final verification

**Files:**
- Modify: `README.md`
- Modify: `plans/2026-11-28-mac-veyra-roadmap.md`
- Test: full deterministic simulation and local playback

- [ ] **Step 1: Document new architecture**
- [ ] **Step 2: Update deadline docs to 28 ms**
- [ ] **Step 3: Run final verification**

Run:
```bash
git diff --check
swift build -c release
swift test --filter FramePlanningTests
Tools/make-app.sh
```

Expected: all succeed; local deterministic 30→60 playback has no crash and maintains motion-phase 60 fps.
