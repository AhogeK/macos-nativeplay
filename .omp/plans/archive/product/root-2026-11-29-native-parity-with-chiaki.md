# Plan: Native 60 fps parity with chiaki-ng — Date: 2026-11-29 · Status: completed (native baseline; single-pass Catmull-Rom and HDR parity deferred to the next round)

## Objective — why this plan exists
Native playback (interpolation OFF) is the project's baseline and must be as smooth and as sharp as
direct chiaki-ng. Three measured defects explain the gap:

1. `Renderer.renderFrame` calls `extraStats?(elapsed)` **per frame**. `main.swift`'s closure calls
   `StreamClient.takeInterval()`, which sorts a 512-element array and clears the counters — 60×/s.
   That is why the log shows `cb in 1, dec out 1`: the real bitrate, FEC loss and inbox drops of 59
   out of 60 seconds are discarded before they can be read.
2. Native mode still runs the frame comparator (`FrameCadence.observe`, a per-frame
   `CVPixelBufferLockBaseAddress` + luma diff) and pushes every frame through the serial
   `FrameInterpolator` mailbox, even though nothing is generated. `interpolator` is a `lazy var`, so
   `renderFrame`/`heartbeatTick` instantiate it even with interpolation off.
3. Native presentation pacing is wrong in two ways:
   - HEAD behaviour (present every tick that has a pending frame) puts a Wi-Fi pair on two
     consecutive 8.33 ms beats → the picture advances too fast, then stalls → judder.
   - The uncommitted `PresentationGate` alternative gates on the **display** target clock at
     16.67 ms. The source is 59.94 fps and the panel is 120 Hz, so the two clocks drift and the
     phase mismatch periodically costs a whole beat (`no_pend` every 6–10 s, 25 ms gaps).
   Correct model: the picture's content cadence belongs to the **source**, the display grid belongs
   to the **panel**. Present content on every second vsync (grid-locked, exactly 16.67 ms apart),
   and re-present the current picture on the intermediate vsync so no beat is ever missed.

Clarity defects in the same path: `cleanup`/`deband` default to on and `sharpness` to 0.5, the
native 1080p picture is rendered into an offscreen 1080p texture and then stretched into the drawable
with `filter::linear`, and `Renderer.prepare` builds a pointless 1× MetalFX scaler for native 1080p
while the mode label prefers `fx != nil` over `direct`.

## Affected Files
- `Sources/PS5Stream/Renderer.swift`: stats once per second; native submit bypass; native
  grid-locked pacing with hold; MetalFX 1× creation; mode label order; clean defaults.
- `Sources/PS5Stream/main.swift`: `extraStats` closure stays, but is now called once per second.
- `Sources/PS5Stream/StreamClient.swift`: decode inbox capacity, no silent drop of the oldest
  access unit, explicit keyframe request instead of an asynchronous `false` return.
- `Sources/CPS5/include/ps5.h`, `Sources/CPS5/ps5.c`: expose `ps_session_request_keyframe` to
  Swift (already implemented; needs a reachable declaration and a Swift call site).
- `Tests/FramePlanningTests/`: pure-function coverage for the new pacing and inbox rules.

## Implementation Steps
1. `StreamClient`: raise the inbox capacity to 24; on overflow drop the **newest** unit and request
   an IDR instead of silently discarding the oldest; call `ps_session_request_keyframe` on decode
   failure; `video_cb` always returns `true`.
2. `Renderer`: move the `extraStats` call out of `renderFrame` into `record()`'s 1 s guard.
3. `Renderer`: `submit()` returns to `enqueue` directly when interpolation is off; the comparator
   and the interpolator are only touched in interpolation mode. `interpolator` becomes an optional
   created on demand.
4. `Renderer`: native pacing — content every second vsync (grid-locked), hold the current picture
   on the intermediate vsync by re-presenting the last composited texture; FIFO order; late-drop a
   picture that is more than one slot old instead of stalling.
5. `Renderer`: clean native defaults (`cleanup=false`, `deband=false`, `sharpness=0`), no 1× MetalFX
   for native, correct `direct` label.
6. `Renderer`: cache `window`/`bounds`/`backingScaleFactor`/`maximumFramesPerSecond` on the main
   thread; the render queue reads the cached values only.
7. Tests + verification: focused tests, release build, deterministic 30 fps clip replay showing a
   flat 16.67 ms content cadence, then a live PS5 run for the user to confirm.

## Dependencies
- chiaki-ng's `ps_session_request_keyframe` (`chiaki_session_request_idr`).
- `FramePlanning` test target for the pure pacing/inbox rules.

## Success Criteria — measurable
- The stats line reports real values every second: `net ≈ 30–90 Mbit/s`, `cb in ≈ 60`,
  `dec out ≈ 60`, `inbox drop 0`.
- Native replay of a 30 fps game in the 60 fps transport: `shown 60 fps`, `skipped 0`,
  content gap p50 16.7 ms / p95 ≤ 17 ms, no `no_pend` spikes, holds counted and visible.
- `cadence.observe` and `FrameInterpolator.push` are provably not executed in native mode
  (instrumented counters).
- No picture is dropped by the inbox in a 10 s run; a decode failure produces one IDR request.
- Native mode labels `native`, not `MetalFX`, and renders one pass into the drawable viewport.

## Result — what actually shipped (2026-11-29)
1. `StreamClient`: inbox capacity 24; overflow drops the newest access unit and now calls
   `ps_session_request_keyframe` through a dedicated serial queue; decode failures request a
   keyframe too; `video_cb` always returns `true`; the dead `needsIDR` flag was removed.
2. `Renderer`: `extraStats` moved out of `renderFrame` into `record()` after its 1 s guard. The
   network/decode/FEC counters are no longer cleared 60×/s.
3. `Renderer.submit`: native playback returns to `enqueue` before any comparator or mailbox work;
   `interpolator` is a stored optional created only when generation is enabled.
4. Native pacing is **beat-counted**, not timestamp-gated: present one picture every
   `round(1 / (60 × displayLink.duration))` beats (2 on 120 Hz, 1 on 60 Hz). This is grid-locked,
   cannot drift against 59.94 fps, and cannot stall when a render lands late. A single missed beat
   (`no_pend`) is still possible and is left visible in telemetry.
5. Native defaults: `cleanup=false`, `deband=false`, `sharpness=0`. The 1× MetalFX scaler is no
   longer built (`outW > srcW || outH > srcH`) and the label order is `direct → native` before
   `fx → MetalFX`.
6. Clarity: native 1080p is still rendered into the offscreen RGB texture, but it is now scaled
   **once** with `MPSImageLanczosScale` to the drawable's fitted 16:9 picture area and presented
   1:1, instead of a full-screen bilinear stretch. HDR keeps the PQ-domain present path.
7. `window` / `bounds` / `backingScaleFactor` / `maximumFramesPerSecond` are cached on the main
   thread (`layout`, `viewDidChangeBackingProperties`, `viewDidMoveToWindow`); the render queue
   reads only the cache and no longer mutates `metalLayer` properties. Layer colour-space writes
   are dispatched to the main thread.

## Verification — local, deterministic
- `git diff --check` clean; `swift build -c release`; `swift test --filter FramePlanningTests`
  35/35 in 8 suites; `Tools/make-app.sh` build 31.
- Native, `/tmp/ps5-60fps-sample.mov`, clean defaults (`--output-height 0 --no-deband`):
  `in 59–60 fps, shown 60 fps, skipped 0`, `GPU 2.0–2.3 ms`, `queue peak 1–2`,
  `no_pend 0`, `throttle 60–61`, label `native SDR`.
- Same clip with `PS5STREAM_BURST=1` (Wi-Fi pair delivery): `shown 60 fps, skipped 0`,
  `GPU 1.9–2.4 ms`, `queue peak 2`, one `no_pend 1` across five seconds.
- Not yet verified: live PS5 run, and the restored `net` / `cb in` / `dec out` / `inbox drop`
  columns (the file-playback harness has no `StreamClient` interval to report).
- Live PS5, foreground, Build 31 with the one-beat cooldown (299 stats seconds, 276 composited):
  `shown` average 59.6 fps; `present gap p95 != 16.7/16.7` in 21 of 276 composited seconds (7 %,
  was 28 % with fixed-parity beat counting); `shown < 59` in 9 seconds; `skipped > 0` in 13
  seconds; `no_pend > 0` in 24 seconds; `net` 5–43 Mbit/s; `cb in`/`dec out` 60–62 with
  `inbox drop 0`, `lost 0`, `decode errors 0`; GPU 1.9–3.3 ms; queue peak 2–3.
- 28 seconds reported no `present gap`: the window was not composited (WindowServer stopped
  presenting while the app was in the background), matching the expert's occlusion explanation.
  The chiaki callback p95 rose to 0.75 ms during that window and fell back to 0.08 ms after.
- Residual: 17 of the 23 imperfect seconds have no missed beat, so the remaining 25 ms gap comes
  from present-time jitter. Grid-locking the present to the vsync boundary would even it out but
  costs up to one beat of latency; not applied.

- After the review fixes (backlog drain, activeCalls session lifetime, per-second callback window,
  IDR-preserving inbox, whole-pixel present), live PS5 foreground, 199 stats seconds / 191
  composited: `latency p50` average **17.7 ms, max 37 ms** (was pinned at 35–43 ms); `queue peak`
  never reached 3 (0/191); `skipped > 0` in **2 seconds** (was 13); `shown < 59` in 4 seconds;
  `shown` average 59.6; `present gap` 16.7/16.7 in 167/191 seconds, 25 ms p95 in 24; `lost > 0` in
  1 second, decode errors 0, inbox drop 0; GPU 1.95–2.17 ms.
- Still open: 16 of the 24 imperfect seconds have no missed beat (present-time jitter); the
  single-pass anti-ringing Catmull-Rom present and HDR parity are not implemented.
