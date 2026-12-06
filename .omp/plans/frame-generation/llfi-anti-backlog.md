# LLFI Anti-Backlog Implementation Plan — STOPPED / REVERTED
Status: 2026-12-05. This plan's runtime implementation caused the PS5 video stream to stall after
~10 decoded frames. `FrameInterpolator.swift` and `Renderer.swift` were restored to HEAD; the
verified HEAD frame-generation path sustains 120 fps. Do not reimplement as written.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop 60→120 Hz LLFI queue雪崩 by replacing split enqueue with atomic frame units, bounded latest-wins state, and monotonic sourceToken filtering while keeping Classic + Clamped CAS.

**Architecture:** `FramePlanning` owns a pure state machine for upstream and downstream slots. `FrameInterpolator` emits only atomic units and converts overload into real-only bypass. `Renderer` holds at most one queued unit plus one active unit; an interpolated pair is locked across both display beats. `CAMetalDisplayLink` is a separate later A/B step, not part of the backlog fix.

**Tech Stack:** Swift 5.9, macOS 27, XCTest, VideoToolbox, CoreVideo, Metal, CADisplayLink, Stage0Trace JSONL.

**Spec:** `.omp/report/renderer-latency/low-latency-phase0-instrumentation.md` plus the user-approved 2026-12-05 contracts below.

## Global Constraints

- Work only on `develop`; do not commit or push runtime code without explicit user authorization in that turn.
- High-buffer VTFRC is STOPPED; `/tmp/ps5stream-high-buffer-rollback-20261205-115227/` stays sealed.
- Only `CAMetalDisplayLink` presentation and `AudioPlayer.playerTime(forNodeTime:)` may be selectively reintroduced, and only as separate steps after explicit approval.
- Preserve SDR `420v` and HDR `x420`; preserve Classic, deband, Clamped CAS, and existing HDR handling.
- LLFI physical throughput stays around 50–70%; the goal is no backlog, not 100% interpolation.
- Upstream: one `inFlight` VT job plus at most one `pendingSlot`; queue depth must never exceed one frame.
- Downstream: one `queuedUnit` plus one `activeUnit`; a started interpolated pair plays both beats atomically.
- Reject any sourceToken `<= lastAcceptedSourceToken`; stale VT results must not enter the renderer.
- Stage0Trace must keep accurate real/generated, `fi`, `fi-pair`, `dec→pre`, and presentedTime fields.

## Review Focus

- FI takes 22 ms: the next source frame must not create a second pending frame; queue stays <= 1 unit.
- FI takes > 35 ms: pending source must be emitted real-only and the stale VT result discarded by token.
- New unit arrives after pair beat 1: the pair must still finish beat 2 before the new unit is presented.
- Window pause/hide: queued unit and pending slot are discarded; no CVPixelBuffer pool exhaustion.
- HDR `x420` and SDR `420v`: real-only and pair paths must keep Classic/CAS and attachment handling.

---

### Task 1: Pure FrameGenerationFlow state machine and tests

**Files:**
- Create: `Sources/FramePlanning/FrameGenerationFlow.swift`
- Create: `Tests/FramePlanningTests/FrameGenerationFlowTests.swift`

**Interfaces:**
- Produces for Task 2: `public enum AtomicFrameUnitID: Hashable { case interpolatedPair(sourceToken: UInt64); case realOnly(sourceToken: UInt64) }`
- Produces for Task 2/3: `public enum FrameGenerationFlow.Event` with `.source(token:UInt64, canInterpolate:Bool)`, `.interpolationCompleted(token:UInt64, succeeded:Bool)`, `.handOffToPreRender`, `.finishDisplayBeat`, `.pause`.
- Produces for Task 2/3: `public enum FrameGenerationFlow.Output: Equatable` with `.startInterpolation(anchorToken:UInt64, sourceToken:UInt64)`, `.enqueueRealOnly(UInt64)`, `.enqueuePair(UInt64)`, `.discardStale(UInt64)`, `.discardUnit(AtomicFrameUnitID)`, `.presentUnit(AtomicFrameUnitID, beat:Int)`, `.none`.
- Produces: `public struct FrameGenerationFlow` with `init()`, `mutating func handle(_ event: Event) -> [Output]`, and public read-only `inFlightToken`, `pendingToken`, `lastAcceptedSourceToken`, `queuedUnit`, `activeUnit`, `activeBeat`.

- [ ] **Step 1: Write failing tests for monotonic sourceToken**

```swift
func testLateSourceTokenIsDiscarded() {
    var flow = FrameGenerationFlow()
    XCTAssertEqual(flow.handle(.source(token: 10, canInterpolate: false)),
                   [.enqueueRealOnly(10)])
    XCTAssertEqual(flow.handle(.source(token: 10, canInterpolate: false)),
                   [.discardStale(10)])
    XCTAssertEqual(flow.lastAcceptedSourceToken, 10)
}
```

- [ ] **Step 2: Write failing tests for one pending slot and slow FI bypass**

```swift
func testSlowInterpolationKeepsAtMostOnePendingFrame() {
    var flow = FrameGenerationFlow()
    XCTAssertEqual(flow.handle(.source(token: 1, canInterpolate: true)),
                   [.startInterpolation(anchorToken: 0, sourceToken: 1)]) // after an initial real token 0
    XCTAssertEqual(flow.handle(.source(token: 2, canInterpolate: true)), [.none])
    XCTAssertEqual(flow.handle(.source(token: 3, canInterpolate: true)), [.enqueueRealOnly(2)])
    XCTAssertEqual(flow.pendingToken, 3)
}
```

Use a setup event that accepts token 0 before token 1 if the initial anchor needs it; the assertion must prove `pendingToken` never holds more than one token.

- [ ] **Step 3: Write failing tests for stale VT completion and atomic pair playback**

Assert all of the following:
- After token 2 is emitted real-only, `.interpolationCompleted(token: 1, succeeded: true)` must not
  enqueue a pair. It returns `.discardStale(1)` then starts token 3 from anchor 2.
- `.enqueuePair(4)` followed by `.handOffToPreRender` returns `.presentUnit(.interpolatedPair(sourceToken: 4), beat: 1)`.
- A `.source(token: 5, canInterpolate: false)` during active pair playback may replace `queuedUnit`, but `.finishDisplayBeat` still returns beat 2 of token 4 before token 5.
- `.pause` discards `queuedUnit`, `pendingToken`, and `anchorToken`, but does not clear an already active pair; a later callback from the paused generation is stale and must be discarded.

- [ ] **Step 4: Run focused tests and confirm they fail**

Run: `swift test --filter FrameGenerationFlowTests`
Expected: compile failure or assertion failure because the type is not implemented.

- [ ] **Step 5: Implement `FrameGenerationFlow`**

Rules:
- `.source(token:canInterpolate:)` rejects `token <= lastAcceptedSourceToken`; with no `inFlightToken` and a valid anchor, it starts interpolation; otherwise it emits real-only and advances the anchor.
- With `inFlightToken` occupied and empty `pendingToken`, store the new token. With both occupied, emit the old pending token real-only, advance the anchor to it, and replace `pendingToken` with the new token.
- `.interpolationCompleted(token:succeeded:)` discards token mismatches and any
  `token <= lastAcceptedSourceToken`, including a paused/nil anchor. A stale completion must still
  clear `inFlightToken` and immediately start `pendingToken` from the latest accepted anchor.
  A current success enqueues `.interpolatedPair(token)`; failure enqueues `.realOnly(token)`.
  Both advance anchor and `lastAcceptedSourceToken`. After clearing `inFlightToken`, any pending
  token starts from the new anchor.
- `.handOffToPreRender` only takes `queuedUnit` when `activeUnit == nil`; `.finishDisplayBeat` advances a pair from beat 1 to beat 2 and then clears it.

- [ ] **Step 6: Run focused tests and confirm they pass**

Run: `swift test --filter FrameGenerationFlowTests`
Expected: all tests pass.

- [ ] **Step 7: Run full checks**

Run: `swift build && swift test && .omp/tools/check-ai-boundary.sh && git diff --check`
Expected: all pass.

### Task 2: FrameInterpolator upstream single-slot wiring

**Files:**
- Modify: `Sources/PS5Stream/FrameInterpolator.swift`
- Test: `Tests/FramePlanningTests/FrameGenerationFlowTests.swift` stays the policy authority

**Interfaces:**
- Consumes: `FrameGenerationFlow` from Task 1.
- Produces: `onOutput` for a pair with `token`, `interpolated`, `real`, `interpolatedPTS`, `realPTS`, `fiMs`; `onRealOnly` for bypass frames with the same token contract.

- [ ] **Step 1: Replace ad-hoc `queuedFrame`/`queuedPrevious` transitions with `FrameGenerationFlow` outputs**

`submit` must call `flow.handle(.source(token:canInterpolate:))` under the existing lock. Static/scene-cut checks remain in `process`; if they reject interpolation, call `flow.handle(.interpolationCompleted(token:succeeded: false))`.

- [ ] **Step 2: Route completion through the flow**

`processor.process` completion must translate success/failure into `.interpolationCompleted(token:succeeded:)`, then execute returned outputs. Stale generations and stale sourceTokens must never call `onOutput` or `onRealOnly`.

- [ ] **Step 3: Preserve VT resource contracts**

Keep `generation` cancellation, source/destination pools, HDR proxy upshift, attachment validation, and `lastLatencyMs`. Do not change the VT configuration or interpolationPhase.

- [ ] **Step 4: Verify build and focused tests**

Run: `swift build && swift test --filter FrameGenerationFlowTests`
Expected: pass, with no VT code compiled into FramePlanning tests.

### Task 3: Renderer atomic frame units and latest-wins playout

**Files:**
- Modify: `Sources/PS5Stream/Renderer.swift`
- Modify: `Sources/PS5Stream/Stage0Trace.swift` only if a new trace field is required

**Interfaces:**
- Consumes: `FrameInterpolator.Output` and `AtomicFrameUnitID` from Task 1.
- Produces: runtime atomic unit type, e.g. `AtomicFrameUnit.interpolatedPair(mid:real:sourceToken:...)` and `.realOnly(real:sourceToken:...)`.

- [ ] **Step 1: Add runtime AtomicFrameUnit and sourceToken guard**

Store `lastAcceptedSourceToken` in Renderer. Any unit with `sourceToken <= lastAcceptedSourceToken` is dropped before queuing. Keep the non-frame-generation `pending` path unchanged.

- [ ] **Step 2: Replace frame-generation `pending` with `fgQueuedUnit` and `fgActiveUnit`**

When a new unit arrives and `fgQueuedUnit` is unfetched, atomically replace it. Replacing an interpolated pair releases both pixel buffers and emits `.discardUnit` so Stage0Trace closes the discarded timing entry. When `fgActiveUnit` is a pair, it remains locked until beat 2 is presented.

- [ ] **Step 3: Route preRender through existing Classic/CAS path**

For each beat, select `mid` then `real` for a pair, or `real` for real-only, and pass it through the existing `preRender(frame:slot:out:resolution:)` and present path. Do not modify shaders, restoration mode, or CAS logic.

- [ ] **Step 4: Keep Stage0Trace semantics**

`generated` frames trace beat 1; paired `real` frames trace beat 2; direct real-only frames remain separate in JSONL. Keep `fi`, `fi-pair`, `dec→pre`, `presentedTime`, and discarded-unit accounting truthful.

- [ ] **Step 5: Verify build, tests, and boundary**

Run: `swift build && swift test && .omp/tools/check-ai-boundary.sh && git diff --check`
Expected: pass; no runtime commit without explicit authorization.

### Task 4: Phase 0 A/B verification and optional presentation A/B

**Files:**
- Modify: none initially; only add a report under `.omp/report/renderer-latency/` if separate presentation A/B is approved.
- Baseline: `.omp/report/renderer-latency/low-latency-phase0-instrumentation.md`, run `10-07-37Z-53982.jsonl`.

**Interfaces:**
- Consumes: Stage0Trace JSONL from the built app.

- [ ] **Step 1: Capture anti-backlog-only run**

Build, then run for 90 s in an ordinary window, SDR, VSync + Frame Generation:

```bash
defaults write local.ps5stream.player lowLatency -bool NO
defaults write local.ps5stream.player frameGeneration -bool YES
PS5STREAM_PHASE0_JSONL=1 \
  build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --windowed --seconds 90
```

Record the printed `/tmp/ps5stream-phase0-*.jsonl` path.

- [ ] **Step 2: Check anti-backlog hard gates**

Against baseline `39.66/51.99 ms` dec→pre and `85.78/100.80 ms` real dec→pres:
- `dec→pre p50 <= 18 ms`, `p95 <= 24 ms`.
- `real dec→pres p50 <= 45 ms`.
- Zero queued units above one, zero sourceToken reversals, zero buffer pool exhaustion.
- `Classic + Clamped CAS` visible in HUD/UI; no color banding regression.

- [ ] **Step 3: Separate CAMetalDisplayLink A/B**

Only if Step 2 passes, reintroduce the sealed `CAMetalDisplayLink` presentation wrapper as a separate change. Repeat the 90 s capture and require `real dec→pres p50 <= 35 ms` plus stable `8.3 ms` present gaps. If it regresses, revert only the presentation wrapper.

- [ ] **Step 4: Record outcome**

Write the measured paths, percentile tables, pass/fail, and any reverted wrapper into `.omp/report/renderer-latency/llfi-anti-backlog/report.md`, with the raw console log and JSONL copy in the same folder; update `.omp/report/README.md` in the same round.

## Self-Review

- Spec coverage: four hard contracts are in Task 1/2/3; presentation separation and gates are in Task 4.
- Types: `AtomicFrameUnitID`, `Event`, `Output`, and `FrameGenerationFlow` names are consistent across tasks.
- Review focus: each listed failure mode has a test or a live gate.
- Proportion: runtime bodies are left to the implementer; the plan fixes names, state rules, and acceptance values only.
