# LLFI anti-backlog Task 4 capture attempt (blocked)

Date: 2026-12-05 · Status: BLOCKED — console session was already in use.

## What was built

Runtime changes for `.omp/plans/frame-generation/llfi-anti-backlog.md` Tasks 1–3 are implemented and verified
locally but remain uncommitted, as authorized:

- `FrameGenerationFlow`: monotonic sourceToken, one inFlight + one pending slot, stale-completion
  slot release, pause anchor clearing, atomic pair beats.
- `FrameInterpolator`: flow-driven upstream with bounded frame-input cache; VT/HDR contracts kept.
- `Renderer`: latest-wins atomic frame units, tested beat cursor, buffer discard accounting.
- `Stage0Trace`: `frameRole` distinguishes generated / pairedReal / directReal / discarded, and
  discarded records are excluded from latency percentiles.

Local verification after the final fix pass:

- `swift test --filter FrameGenerationFlowTests`: 10/10 passed.
- `swift test`: 159/159 passed.
- `.omp/tools/check-ai-boundary.sh`: PASS.
- `git diff --check`: PASS.
- `Tools/make-app.sh`: built `build/PS5Stream.app` version `0.2.0-fg-baseline`, build 99.

Fresh-context review found two Critical issues before this build: the renderer beat cursor never
advanced, and the memory-emergency path unlocked an unheld lock. Both were fixed before packaging;
the beat fix has focused RED→GREEN tests. No Important or Minor review findings were reported.

## Capture command

```bash
defaults write local.ps5stream.player lowLatency -bool NO
defaults write local.ps5stream.player frameGeneration -bool YES
PS5STREAM_PHASE0_JSONL=1 \
  build/PS5Stream.app/Contents/MacOS/PS5Stream \
  --host 192.168.5.224 --windowed --screen builtin --seconds 90
```

Raw console output: `console.log` in this folder.

## Observed result

The run exited after about 15.5 s, not 90 s. The decisive console lines are:

```text
stage0: phase0 JSONL /tmp/ps5stream-phase0-2026-12-05T04-44-53Z-1269.jsonl
chiaki: Reported Application Reason: 0x80108b10 (Remote is already in use)
stream: ended (Remote Play on Console is already in use)
quitting: Remote Play on Console is already in use
```

Heartbeat also reported `visible no`, `link ticks 804`, `taken 0`, `ready 0`. No JSONL file was
written at the printed path, so there is no valid 90 s sample to analyze.

## Gate decision

No gate result can be claimed from this attempt. The anti-backlog hard gates remain unevaluated
against baseline `10-07-37Z-53982.jsonl`:

- `dec→pre p50 <= 18 ms`, `p95 <= 24 ms`
- `real dec→pres p50 <= 45 ms`
- zero queued units above one, zero sourceToken reversals, zero pool exhaustion
- `Classic + Clamped CAS` visible, no color-banding regression

## Required retry conditions

1. Close the other Remote Play session attached to `192.168.5.224`.
2. Keep the app in a visible ordinary window; `visible no` means occlusion paused presentation.
3. Re-run the exact command above for the full 90 s.
4. Copy the printed JSONL into this folder as `phase0-raw.jsonl`, then compute and record the gates
   in `report.md`.

No `CAMetalDisplayLink` presentation wrapper was reintroduced; it stays deferred until these gates
pass, as required by the plan.

## First-frame hang: root cause and fix

User then reported that audio worked but the window spun as soon as video opened. A hung debug
process was still alive, so the main-thread stack was captured directly:

- `hang-sample.txt`: main thread blocked in `RenderView.displayLinkTick` at `Renderer.swift:931`
  on `_pthread_mutex_firstfit_lock_wait`.
- `hang-lldb.txt`: preRender, heartbeat, Metal completion, and decoder callback were all waiting
  on the same `Renderer.lock`. No thread was executing a locked Renderer critical section.

That pattern means the lock had already been released by an unbalanced unlock. Root cause: the
anti-backlog preRender loop called `takeNextFrameForPreRender`, which requires `lock` to be held,
after `self.lock.unlock()`, then unlocked again. First video frames made it deterministic.

Fix: restore `self.lock.lock()` immediately before `takeNextFrameForPreRender` in
`Sources/PS5Stream/Renderer.swift`.

Verification after the fix:

- `swift build`: PASS.
- `swift test`: 159/159 PASS.
- `Tools/make-app.sh`: rebuilt `build/PS5Stream.app`, version `0.2.0-fg-baseline`, build 99.
- `.omp/tools/check-ai-boundary.sh` and `git diff --check`: PASS.

This lock fix has no isolated unit harness; evidence is the captured stack, code-path trace, full
suite, and rebuilt binary. The live 90 s gate capture still needs a free PS5 session and a visible
ordinary window.

## Second hang: preRender loop retained the lock

The first lock fix was necessary but not sufficient. The rebuilt app still produced audio with no
video. A fresh sample and lldb trace showed the same pattern: all Renderer threads waited on
`Renderer.lock`. This time the stack of `startPreRenderLoop` showed it waiting at the loop's first
lock while still owning the lock from the previous iteration.

Root cause: at the end of `startPreRenderLoop`, the anti-backlog rewrite added
`self.lock.lock()` before reading `more`, but the matching `self.lock.unlock()` had been dropped.
The thread therefore re-entered the loop with the lock held.

Fix: restore `self.lock.unlock()` after the `more` calculation in `Sources/PS5Stream/Renderer.swift`.

Evidence copied into this folder:

- `no-picture-sample.txt`
- `no-picture-lldb.txt`

Verification after the second fix:

- `swift build`: PASS.
- `swift test`: 159/159 PASS.
- `Tools/make-app.sh`: rebuilt `build/PS5Stream.app`, build 99.
- `.omp/tools/check-ai-boundary.sh` and `git diff --check`: PASS.

Live picture/pacing acceptance still requires a rerun with a free PS5 session.

## Occlusion pause caused 0 FPS, freezes, and cross-gap ghosting

User then reported audio present but FPS 0 on open, single-digit FPS while moving, frozen frames,
and ghost trails. A fresh process sample showed no lock deadlock: main thread idle, worker threads
waiting on their normal semaphores. The decisive evidence is `phase0-current.jsonl`:

- 83 total records over 44.36 s; only 62 valid presents (~1.4 presented frames/s).
- Presented-gap p50 `200 ms`, p95 `3441.66 ms`, max `10199.97 ms`.
- Token sequence jumped from `6` to `618` across a 10.2 s gap while decoding/audio continued.
- `frameRole` counts: 38 generated, 38 pairedReal, 7 directReal.
- `dec→pre` p50 `35.69 ms`; `dec→pres` p50 `76.98 ms` — neither explains the multi-second gaps.

Root cause: `updatePauseState` still treated `occlusionPaused` as presentation pause, despite the
displayLink comment stating occlusion must not stop presentation. macOS reports `visible=no` for
windows that are still on screen; that paused displayLink/preRender while the decoder kept
advancing tokens. On resume, stale anchor/interpolation produced visible ghost trails.

Fix: `PresentationPausePolicy` now defaults to ignoring occlusion; only screen sleep or an inactive
session pause presentation. `PS5STREAM_PAUSE_ON_OCCLUSION=1` restores the old behavior.

Verification:

- `swift test --filter PresentationPausePolicyTests`: 3/3 PASS.
- `swift test`: 162/162 PASS.
- `Tools/make-app.sh`: rebuilt `build/PS5Stream.app`, build 99.
- `.omp/tools/check-ai-boundary.sh` and `git diff --check`: PASS.

Live picture/pacing reacceptance still requires a fresh 90 s run with the rebuilt app.

## Final outcome: anti-backlog runtime reverted; HEAD frame generation restored

Further controlled repro showed the anti-backlog implementation itself was the regression:

- Low Latency on the same app/PS5: 60 decoded and presented frames/s.
- Frame Generation with the anti-backlog runtime: decoder stopped after ~10–12 callbacks;
  `decode age` and `emit age` froze while `link ticks` continued at 120/s.
- Disabling VTFrameProcessor processing, changing source-buffer retention, deferring FI startup,
  disabling display sync, and ignoring occlusion did not restore video.
- Restoring `Sources/PS5Stream/FrameInterpolator.swift` and `Sources/PS5Stream/Renderer.swift`
  from HEAD restored the stream immediately.

Verified after restore:

- Frame Generation: `in 120 fps`, `shown 120 fps`, `skipped 0`, `present gap 8.3/8.3/8.3 ms`.
- No lock waits or decoder stall in the 15 s console capture.
- Dead anti-backlog code removed; Phase0Trace/Stage0Trace restored to HEAD where the added fields
  were no longer used.
- `swift build`, `swift test`, `Tools/make-app.sh`, boundary and diff checks: PASS.

Conclusion: the LLFI anti-backlog plan is STOPPED/REVERTED. The prior HEAD frame-generation path is
the working baseline and should be preserved until any future rewrite is proven against this exact
live repro.
