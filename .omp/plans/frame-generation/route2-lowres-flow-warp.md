# Route 2 Low-Resolution Flow Warp Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or
> superpowers:executing-plans. This plan is completed; do not execute without a new decision.

**Goal:** Build offline probes deciding whether low-resolution motion plus 1080p warp can meet
the 5 ms compute gate and pass HUD/occlusion visual arbitration.

**Architecture:** A standalone Swift CLI reads PS5 420v fixtures, uses Metal compute for
downsample, flow-upsample and warp, uses `VTOpticalFlowConfiguration` for flow at 480×270,
640×360 and 960×540, and emits JSON timing plus optional raw outputs. A Python helper builds
comparison PNG/video strips. No App runtime path changes.

**Tech Stack:** Swift 6 / Metal / VideoToolbox `VTOpticalFlowConfiguration` / CoreVideo IOSurface / Python 3 / ffmpeg.

**Spec:** `.omp/design/frame-generation/route2-lowres-flow-warp.md`

## Global Constraints

- Do not modify `Sources/`, `Tests/`, `README.md`, or the App runtime.
- Fixtures: `.omp/research/restoration/restoration-b/task4-heldout/fixtures/{scene1-hud,scene4-motion}`.
- Compute gate: isolated full-chain p95 `<= 5.0 ms`; no gate pass above 5 ms.
- Runtime safety margin for any future discussion: `4–6 ms`.
- Full chain timing must include GPU downsample, Apple flow, flow upsample, 1080p warp,
  occlusion/HUD gating, and output write.
- Apple flow source format is `RGhA`; flow output is `2C0h`. Format conversion and binding cost are in scope.
- Visual hard stop: obvious HUD tearing/double image or unacceptable disocclusion ghosting in `scene4-motion`.
- No commit without explicit user authorization.

## Review Focus

- `scene1-hud` with moving background: static HUD must not be dragged or doubled.
- `scene4-motion` disocclusion: character/terrain edges must not ghost severely.
- `960×540` flow output grid: flow format binding and upsample must be counted.
- Quality vs normal flow: quality mode must not silently hide a CPU/GPU copy cost.
- First/last frame: sequential optical-flow mode must not invalidly reference an absent frame.

---

### Task 1: Apple flow full-chain compute probe

**Files:**
- Create: `.omp/tools/route2-flow-warp-compute.swift`
- Create: `.omp/tools/route2-flow-warp-compute-test.py`
- Modify: `.omp/report/README.md` after results

**Interfaces:**
- Consumes: raw `frame-%03d.bin` 1920×1080 420v fixtures and `meta.json`.
- Produces: JSON with `resolution`, `quality`, `p50/p95/p99/max`, `errorCount`, `outputFrames` when requested.

- [ ] **Step 1: Write the failing contract test**
  Assert the CLI emits required JSON fields, zero errors, 300 timed records, and p95 <= 1e6 on a 3-frame smoke run.

- [ ] **Step 2: Run the test and verify it fails**
  Run: `python3 .omp/tools/route2-flow-warp-compute-test.py`
  Expected: missing source file.

- [ ] **Step 3: Implement the CLI skeleton and JSON contract**
  Parse `--fixtures --width --height --quality --warmup --iterations --emit-frames`.

- [ ] **Step 4: Implement GPU 420v-to-RGhA downsample shader**
  Bind Y/CbCr through `CVMetalTextureCache`; write `kCVPixelFormatType_64RGBAHalf` buffers.

- [ ] **Step 5: Implement Apple optical-flow stage**
  Use `VTOpticalFlowConfiguration`, sequential `VTOpticalFlowParameters`, and caller-allocated
  forward/backward `VTFrameProcessorOpticalFlow` buffers.

- [ ] **Step 6: Implement flow upsample + 1080p warp shader**
  Bind `2C0h` flow, synthesize midpoint luma with consistency weighting and HUD/static gating,
  write 1080p 420v output.

- [ ] **Step 7: Make the contract test pass**
  Run: `python3 .omp/tools/route2-flow-warp-compute-test.py`
  Expected: PASS.

- [ ] **Step 8: Run the full matrix**
  Run three resolutions × two quality modes with 20 warmup and 300 timed iterations; save JSON under `/tmp`.

- [ ] **Step 9: Commit is not authorized**
  Do not commit.

### Task 2: Visual comparison export

**Files:**
- Create: `.omp/tools/route2-visual-strip.py`
- Create: `.omp/report/frame-generation/route2-lowres-flow-warp.md`

**Interfaces:**
- Consumes: raw output frames from Task 1 and existing Apple LLFI fixtures where available.
- Produces: PNG/video strips under `/tmp/route2-visual/` and a report with keep/stop decision.

- [ ] **Step 1: Write failing visual contract test**
  Assert the helper refuses missing input frames and accepts a set with matching frame counts.

- [ ] **Step 2: Implement raw 420v to PNG conversion**
  Apply BT.709 limited-range conversion and chroma upsample; write one PNG per frame.

- [ ] **Step 3: Implement side-by-side 1:1 crop export**
  Export `scene1-hud` and `scene4-motion` crops with three columns: repeat, Apple LLFI, low-res flow warp.

- [ ] **Step 4: Implement 120 fps and 0.5× 60 fps videos**
  Use ffmpeg; do not alter source data.

- [ ] **Step 5: Run visual export and inspect at least one static crop per scene**
  Expected: HUD/double-image and disocclusion notes recorded.

- [ ] **Step 6: Write report with keep/stop decision**
  Include compute numbers, visual findings, and explicit branch.

### Task 3: Route 1 tail diagnosis and final checks

**Files:**
- Create: `.omp/tools/low_latency_tail_analysis.py`
- Create: `.omp/report/renderer-latency/low-latency-route1-tail.md`

**Interfaces:**
- Consumes: `/tmp/ps5stream-phase0-2026-12-04T10-09-19Z-54614.jsonl`.
- Produces: root-cause summary for p95 tail and steady fallback.

- [ ] **Step 1: Run the offline analyzer on the existing Low latency trace**
  Expected: fallback window and stage p95 attribution printed.

- [ ] **Step 2: Write the route 1 report**
  State whether the tail is presentation/VSync alignment or upstream jitter/decode.

- [ ] **Step 3: Run final checks**
  Run AI boundary check, `git diff --check`, focused tests, and report line-length check.

## Result

Apple full-chain compute failed the `p95 <= 5.0 ms` gate at every tested resolution and quality.
Best p50 was `7.03 ms`; p95 stayed in the `20 ms` range for the stage-split reruns. Downsample and
warp were cheap; Apple optical flow was the entire cost. Three-way visual strips were generated,
but `scene4-motion` has no HUD overlay, so the moving-background/static-HUD case remains open.
Apple-flow branch is STOP for runtime candidacy. Hand-written 3-level Metal pyramid remains the
only route-2 candidate. Evidence:
`.omp/report/frame-generation/route2-lowres-flow-warp.md`.

## Final result

Handwritten 3-level Metal pyramid passed compute (`p95 1.03–1.56 ms`) but failed visual
usefulness: ungated output has square flow artifacts and broken edges; consistency-gated output
is nearly identical to repeat. Apple flow failed compute. Both route-2 branches STOP as currently
designed. Route 1 remains the default safe base. Evidence:
`.omp/report/frame-generation/route2-lowres-flow-warp.md`.
