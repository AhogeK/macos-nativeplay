# Gate 0 — SDR 1080p sequence capture

Date: 2026-12-02
Plan: `.omp/plans/restoration/1080p-restoration.md`
Scope: SDR, Native 1080p, Low latency mode, Frame generation off.

## Captures

Each capture is 30 decoded frames plus one `packets.jsonl` record per frame.

| Scene | Directory | Frames | Mean Y (frame 15) | Avg packet | Max packet |
|---|---|---:|---:|---:|---:|
| 1 HUD/text (PS5 settings) | `.omp/research/restoration/restoration-gate0/gate0/scene1-hud` | 30 | 87.2 | 0.6 KB | 0.8 KB |
| 2 saturated UI (PS5 home) | `.omp/research/restoration/restoration-gate0/gate0/scene2-saturated-ui` | 30 | 51.4 | 1.5 KB | 3.4 KB |
| 3 dark gradient (night scene) | `.omp/research/restoration/restoration-gate0/gate0/scene3-dark` | 30 | 47.3 | 5.5 KB | 9.8 KB |
| 4 motion/vegetation (day) | `.omp/research/restoration/restoration-gate0/gate0/scene4-motion` | 30 | 77.4 | 44.2 KB | 90.5 KB |

Scene 3: 97.4% of luma samples are below code 64; confirmed dark. Scene 4: mean absolute frame
difference 9.89 for frames 1–15 and 8.79 for 15–30; 23.3% / 18.0% of samples changed by more
than 8 codes. Motion is present.

## Packet structure

All 120 captured frames have exactly one NAL type `1` in `packets.jsonl`; no IRAP or IDR packet
appears in any 30-frame window.

This is consistent with starting each capture mid-GOP on a non-keyframe. It means these captures
cannot establish GOP length, B-frame presence, or keyframe interval. It does not invalidate their
use for artifact inspection or frame-to-frame flicker.

The packet bytes are not monotonic with scene visual complexity: the static HUD/text scene averages
0.6 KB, saturated UI 1.5 KB, dark gradient 5.5 KB, and motion 44.2 KB. This reinforces the design
rule that packet bytes/BPP must not condition restoration.

## Artifact implications

- The four scenes cover text edges, saturated UI, dark gradients, and motion; they are sufficient
  for visual artifact classification and 30-frame flicker checks.
- A separate keyframe/GOP capture is required only if slice QP or B-frame structure is later needed.
  Do not infer GOP structure from these samples.
- No deblocking decision is made from packet bytes alone. The next check is visual: compare the
  decoded frames against the artifact classes before choosing A's filter parameters.

## Next

1. Inspect the four sequences at 1:1 and 2x for blocking, ringing, mosquito noise, chroma bleed,
   and text edge stability.
2. Record the artifact classes and representative frame numbers.
3. Only then implement the Phase A shader primitives.

## Reproduction

`build/PS5Stream.app/Contents/MacOS/PS5Stream --host 192.168.5.224 --windowed`, then press `G`
for each 30-frame sequence. Inputs are SDR by default; Frame generation is off.

## Contact-sheet check

Inspected one representative frame from each sequence at 1:1 and a 2×2 contact sheet. The four
classes are distinct: settings text, PS5 home with red/orange and blue Store card, a dark night
scene, and a daytime vegetation/motion scene.

8×8 luma boundary-vs-interior gradient ratios:

| Scene | Boundary | Interior | Ratio |
|---|---:|---:|---:|
| 1 HUD/text | 2.35 | 2.03 | 1.16 |
| 2 saturated UI | 2.51 | 2.57 | 0.98 |
| 3 dark gradient | 0.54 | 0.45 | 1.20 |
| 4 motion | 2.59 | 2.57 | 1.01 |

These are weak block-boundary signals. Gate 0 does not provide evidence for a deblocking pass;
the A shader should spend its budget on deringing, edge protection, and chroma reconstruction.
The dark-gradient scene has the highest relative boundary ratio but also the lowest absolute
gradient, so it must be checked visually at 2× before accepting a deringing strength.

The 30-frame windows have no IRAP/IDR, so GOP/B-frame structure remains unknown and is not used
for any filter decision. A separate keyframe capture is only needed if slice QP becomes necessary.
