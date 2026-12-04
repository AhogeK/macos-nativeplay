# Native Temporal Probe · Short Design

Date: 2026-12-04 · Status: completed with STOP · User-approved offline spike

## Intent

Test whether motion-compensated temporal luma fusion gives a visible Native 1080p improvement over
`Classic+CAS` without rescaling, texture generation, training, or runtime code. This is a falsifiable
probe, not a product change.

## Chosen approach

Use the existing four 30-frame PS5 held-out sequences. For each frame, align up to three earlier
luma frames with OpenCV Farneback flow, fuse only where aligned values agree, and restore a bounded
high-frequency residual clamped to the current frame's local 3x3 envelope. Compare 1:1 strips against
Off and `Classic+CAS`, with numeric edge, overshoot, and temporal-MAD checks.

## Rejected approaches

- Single-frame CNN: already measured; no visible step over CAS within the safety envelope.
- Perceptual/GAN texture synthesis: violates the zero-hallucination and HUD-safety boundary.
- Anime4K/FBCNN pretrained weights: domain and runtime assumptions do not match this task.
- Dynamic physical-pixel drawable: user explicitly ruled scaling out of this workstream.
- Capture card: different signal chain, not Native 1080p stream optimization.

## Constraints

- Input is `1920x1080` SDR `420v`; output remains `1920x1080`.
- Work only under `.omp/tools/restoration-b/` and `.omp/research/`; no `Sources/` or `Tests/`.
- No model training, no new dependencies beyond NumPy/OpenCV, no product code, no commit.
- No claim of recovering information destroyed by TAA or HEVC; only test measurable fusion gain.
- Hard STOP if motion strips show ghosting/HUD stroke change or no visible gain over CAS.

## Outputs

- `.omp/tools/restoration-b/temporal_probe.py`
- `.omp/tools/restoration-b/tests/test_temporal_probe.py`
- `.omp/research/20261204-temporal-probe/` strips, metrics JSON, short evidence note
- `.omp/report/2026-12-04/restoration-b/native-temporal-probe.md` verdict
