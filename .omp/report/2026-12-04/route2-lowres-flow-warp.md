# Route 2 low-resolution flow + 1080p warp

Date: 2026-12-04 · Status: both Apple-flow and handwritten 3-level Metal probes evaluated

## Scope

Offline only. No App runtime changes. Full chain is timed from 1080p `420v` input through GPU
downsample, Apple optical flow, flow upsample, 1080p bidirectional warp, occlusion/HUD gating, and
1080p output write.

## Tools

- `.omp/tools/route2-flow-warp-compute.swift`
- `.omp/tools/route2-flow-warp-compute-test.py`
- `.omp/tools/route2-metal-pyramid-probe.swift`
- `.omp/tools/route2-metal-pyramid-probe-test.py`
- `.omp/tools/route2-visual-strip.py`
- `.omp/tools/route2-visual-strip-test.py`
- `.omp/tools/low_latency_tail_analysis.py`

## Apple full-chain compute results

30-frame PS5 `scene4-motion`, 20 warmup, 300 timed frames. All runs zero processing errors.

| Source | Quality | Flow grid | p50 | p95 | p99 | max |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| 480×270 | normal | 120×67 | 10.07 ms | 10.89 ms | 25.45 ms | 28.49 ms |
| 480×270 | quality | 120×67 | 12.14 ms | 12.84 ms | 13.18 ms | 25.31 ms |
| 640×360 | normal | 160×90 | 10.60 ms | 12.53 ms | 13.19 ms | 13.35 ms |
| 640×360 | quality | 160×90 | 13.90 ms | 16.96 ms | 17.71 ms | 22.85 ms |
| 960×540 | normal | 240×135 | 12.40 ms | 13.18 ms | 13.92 ms | 17.79 ms |
| 960×540 | quality | 240×135 | 17.70 ms | 19.41 ms | 20.11 ms | 20.66 ms |

Stage-split reruns:

| Source | Quality | Total p50/p95 | Downsample p50/p95 | Flow p50/p95 | Warp p50/p95 |
| --- | --- | --- | --- | --- | --- |
| 480×270 | normal | 7.67 / 22.00 ms | 0.24 / 0.45 ms | 6.84 / 21.26 ms | 0.39 / 0.63 ms |
| 640×360 | normal | 7.03 / 20.36 ms | 0.27 / 0.45 ms | 5.95 / 19.34 ms | 0.68 / 0.82 ms |
| 960×540 | normal | 12.07 / 24.14 ms | 0.29 / 0.47 ms | 11.03 / 23.09 ms | 0.67 / 0.80 ms |
| 480×270 | quality | 11.96 / 23.55 ms | 0.25 / 0.39 ms | 11.07 / 22.67 ms | 0.42 / 0.80 ms |

Decision: **Apple full-chain fails the `p95 <= 5.0 ms` compute gate by a wide margin.** Even the
best p50 (`7.03 ms`) exceeds 5 ms. Downsample and warp are cheap; Apple optical flow is the entire
cost. Do not proceed with Apple flow as the runtime engine.

The high p95 spikes are real timing variance in the isolated process, but they do not affect the
gate decision: neither median nor p95 passes.

## Visual evidence

Three-way strips were generated for `scene1-hud` and `scene4-motion`:

```text
/tmp/route2-hud/out3/
/tmp/route2-visual/out3/
```

Each contains repeat/Apple/warp PNGs, 1:1 HUD and motion crops, `repeat-apple-warp-120fps.mp4`,
and `repeat-apple-warp-halfspeed-60fps.mp4`.

Observed:

- `scene1-hud`: static settings screen. HUD text in the 1:1 crop shows no obvious tearing or
  double image in the warp column. This only proves the static case does not misfire.
- `scene4-motion`: moving golf scene. No obvious character or terrain ghosting in the inspected
  1:1 crop. However this fixture contains no HUD overlay, so it cannot test the critical
  “moving background + static HUD” case.
- The current warp shader has consistency weighting and static/HUD gating, but visual arbitration
  remains incomplete until a fixture with a moving 3D background and static HUD is available.

## Handwritten 3-level Metal pyramid

`.omp/tools/route2-metal-pyramid-probe.swift` runs luma-only coarse-to-fine block matching at
`1/4`, `1/2`, and full target resolution, with mean-normalized 5-tap SAD, forward/backward fields,
flow smoothing, consistency gating, HUD/static gating, 1080p warp, and 420v output write.

| Flow resolution | p50 | p95 | p99 | max |
| --- | ---: | ---: | ---: | ---: |
| 480×270 | 0.68 ms | 1.03 ms | 1.24 ms | 1.83 ms |
| 640×360 | 0.86 ms | 1.36 ms | 1.87 ms | 2.08 ms |
| 960×540 | 1.21 ms | 1.56 ms | 2.04 ms | 2.04 ms |

Compute gate: **PASS**, with a large safety margin.

Visual result is **FAIL**, and this is the important finding:

- Ungated/smoothed flow produced visible square flow artifacts and broken character edges in
  `scene4-motion`. Luma MAE versus repeat was `2.775` with `19.91%` of pixels changing by >2 codes.
- A consistency gate removed the visible artifacts, but the output became nearly identical to a
  repeat frame: MAE `0.167` with `1.24%` of pixels changing by >2 codes. Apple LLFI output changed
  `15.69%` of pixels at MAE `1.83`.
- `scene1-hud` static screen stayed clean, but that does not test a moving background behind HUD.

So the handwritten branch passes timing but fails the useful-interpolation gate: without strong
gating it looks broken; with gating it stops interpolating. This is a visual-quality STOP for this
specific 3-level block-matching prototype, not a compute failure.

## Branch decision

Apple-flow branch: **STOP**, fails compute.
Handwritten 3-level block-matching branch: **STOP as currently designed**, fails visual usefulness.

Route 2 cannot yet produce a runtime candidate. Any future retry needs a materially better motion
model (not the same block matcher with different radii) and must still pass both gates. Route 1
remains the default safe base.

No commit was made.
