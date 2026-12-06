# Native Temporal Probe Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking. Execution here is native because this is a single small
> offline spike with no shared product code.

**Goal:** Falsify or support motion-compensated temporal luma fusion on real PS5 1080p60 sequences
before spending any runtime or training effort.

**Architecture:** A throwaway Python tool reads raw 30-frame `420v` luma, aligns recent frames to
the current frame, fuses only agreeing samples, and writes luma strips/metrics. No app source,
shader, dependency, or persisted setting changes.

**Tech Stack:** Python 3, NumPy, OpenCV, existing raw frame dumps and probe PNGs.

**Spec:** `.omp/design/restoration/native-temporal-probe.md`

## Global Constraints

- No scaling, training, pretrained weights, Metal/Swift code, or commit.
- No product source or XCTest changes.
- Use `.omp/tools/restoration-b/` for code and `.omp/research/frame-generation/temporal-probe/` for output.
- `1920x1080` SDR `420v` only; luma only; chroma stays out of scope.
- Hard STOP if ghosting, HUD stroke change, or no visible gain over `Classic+CAS`.

## Review Focus

- Padded `420v` frame bytes must not corrupt the luma plane.
- Optical flow must map previous frames into current-frame coordinates.
- Fusion confidence must reject disagreeing history at moving edges.
- Envelope clamp must not invent values or alter text geometry.
- Metrics must use the same text ROI and 2-code fraction convention as earlier gates.

---

### Task 1: Frame and fusion primitives

**Files:**
- Create: `.omp/tools/restoration-b/temporal_probe.py`
- Test: `.omp/tools/restoration-b/tests/test_temporal_probe.py`

**Interfaces:**
- `read_luma(path: Path, width: int, height: int, bytes_per_row: int) -> np.ndarray`
- `warp_to_current(previous: np.ndarray, flow: np.ndarray) -> np.ndarray`
- `temporal_fuse(current: np.ndarray, aligned: list[np.ndarray], strength: float) -> np.ndarray`

- [x] **Step 1: Write failing tests for luma strides, warp direction, and clamp**
  Assert padded `bytes_per_row` selects the correct Y bytes; assert a constant rightward flow pulls
  the previous feature left into current coordinates; assert zero strength returns current exactly
  and one aligned frame stays within the current 3x3 envelope.

- [x] **Step 2: Run tests and verify they fail**
  Ran `python3 -m unittest discover -s .omp/tools/restoration-b/tests -p 'test_temporal_probe.py'`;
  failed with `ModuleNotFoundError: temporal_probe`.

- [x] **Step 3: Implement primitives**
  Read padded Y bytes with row stride; used `cv2.remap` with inverse-flow coordinates; fused by
  confidence from aligned-current disagreement, then clamped to current-frame local envelope.

- [x] **Step 4: Run tests and verify they pass**
  Same command; 5 tests passed.

### Task 2: Real-sequence strips and metrics

**Files:**
- Modify: `.omp/tools/restoration-b/temporal_probe.py`
- Output: `.omp/research/frame-generation/temporal-probe/`

**Interfaces:**
- `main()` reads heldout `index.jsonl`, writes frame 15 strips for `scene1-hud` and `scene4-motion`,
  plus `metrics.json` with edge ratio, overshoot fraction, and temporal MAD ratio.

- [x] **Step 1: Add a dry-run file-count check**
  Verified all four clips contain 30 existing raw frames and a usable fixed text ROI before fusion.

- [x] **Step 2: Generate strips and metrics**
  Produced Off / Temporal / CAS strips from the same luma coordinate system and crop; wrote metrics
  with the existing 2-code fraction convention.

- [x] **Step 3: Inspect 1:1 strips**
  Inspected `scene1-hud` and `scene4-motion` strips. Temporal showed no visible crispness gain over
  CAS; scene4 showed an edge-gradient regression.

- [x] **Step 4: Write verdict**
  Wrote `.omp/report/restoration/native-temporal-probe.md` with STOP, exact values,
  visual observations, and no follow-on work.

## Self-Review

- Spec coverage: all rejected approaches stay out; no runtime/training/scaling path is created.
- Types: primitive signatures match their test and `main()` consumers.
- Failure modes: stride, flow direction, clamp, and visual arbitration have explicit steps.
- No commit steps: no authorization was given for a commit.
