# Clamp-First v3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add train/inference-identical local clamp strategies to the 1x luma restorer and run a
three-arm experiment that separates physical peak restoration from true ringing.

**Architecture:** A new clamp helper computes the input's replicate-padded 3x3 envelope and applies
an exact forward hard clamp with STE backward. `train.py` gains a clamp mode; a new gate script
checks validation and heldout contracts per arm. Dataset, baselines, architecture, and high-frequency
weight stay fixed. Passing arms go to Gate 3 visual arbitration only.

**Tech Stack:** Python 3.13, PyTorch, NumPy, OpenCV, existing EnhancementProbe baselines.

**Spec:** `.omp/design/neural-v3-clamp-first.md`

## Global Constraints

- Reuse `dataset-softened-calibrated` and `task4-baselines-softened-calibrated`; do not rebuild.
- Fixed model `base5`; fixed `--gradient-weight 0.5`; 25 epochs x 100 steps.
- Limited-luma normalization is `(code - 16) / 219`; `4 / 219` is 4 codes.
- Fraction gates use the existing `2/255` threshold for comparability; code gates use 219 codes.
- Replicate padding only; zero padding is forbidden for the lower envelope.
- No runtime/shader change, no commit, no push, no Task 4A kernel in this plan.
**Outcome:** three arms completed; all failed the absolute GT-envelope gate, but the gate lacked
Off/CAS baselines. Visual arbitration and real heldout safety terminated the 1x CNN path.
See `.omp/report/2026-12-04/restoration-b/neural-v3-gates.md`.

## Review Focus

- Residual vs full-prediction clamp: tests must prove the emitted output, not the residual, is
  inside the envelope.
- Border semantics: replicate padding must hold the lower envelope at image edges.
- Dark gradients: gated margin must be exactly zero when `hi - lo <= 0.04`.
- Train/inference parity: forward path is hard clamp in both modes; STE affects backward only.
- Per-arm STOP: one failed arm must not suppress a passing sibling arm.

---

### Task 1: Clamp helper and trainer integration

**Files:**
- Create: `.omp/tools/restoration-b/clamp_first.py`
- Modify: `.omp/tools/restoration-b/train.py`
- Test: `.omp/tools/restoration-b/tests/test_clamp_first.py`

**Interfaces:**
- Consumes: `x` and full residual prediction from `ResidualCNN`.
- Produces: `local_envelope(x: Tensor) -> tuple[Tensor, Tensor]`,
  `smoothstep(edge0: float, edge1: float, x: Tensor) -> Tensor`,
  `margin_for(mode: str, lo: Tensor, hi: Tensor) -> Tensor`,
  `clamp_output(raw: Tensor, lo: Tensor, hi: Tensor, margin: Tensor) -> Tensor`,
  `clamp_penalty(raw: Tensor, lo: Tensor, hi: Tensor, margin: Tensor) -> Tensor`.

- [x] **Step 1: Write failing envelope and margin tests**

Assert `local_envelope` uses replicate padding at `(0, 0)` on a constant border; assert
`margin_for("zero", ...) == 0`; assert `margin_for("gated", lo=0.1, hi=0.12) == 0` and
`margin_for("gated", lo=0.1, hi=0.30) == 4/219`; assert `margin_for("constant", ...) == 4/219`.

- [x] **Step 2: Run tests to verify they fail**

Run: `/tmp/restoration-b-venv/bin/python -m unittest discover -s .omp/tools/restoration-b/tests
-p 'test_clamp_first.py' -v`
Expected: FAIL because `clamp_first` is missing.

- [x] **Step 3: Implement clamp helpers**

Implement the exact signatures with `F.pad(..., mode="replicate")`, 3x3 max pool stride 1,
`smoothstep(0.04, 0.18, hi - lo)`, and clamped output plus STE:
`out = raw + (torch.clamp(raw, lo - m, hi + m) - raw).detach()`.

- [x] **Step 4: Add failing STE and penalty tests**

Assert clamped output is within `[lo - m, hi + m]`; assert gradient from `out.sum()` back to `raw`
is nonzero for an out-of-envelope element; assert penalty is zero inside and positive outside.

- [x] **Step 5: Implement penalty and integrate trainer**

Add `0.05 * (relu(raw - hi - m).mean() + relu(lo - m - raw).mean())` to the loss when clamp mode
is active. Add `--clamp-mode` choices `none / zero / gated / constant`, default `none`; existing v2
runs remain reproducible. Add validation metrics `ringingModelVsGt` and
`envelopeModelVsDegraded` from `local_overshoot` to each run summary.

- [x] **Step 6: Verify full tool suite**

Run the full `.omp/tools/restoration-b/tests` suite.
Expected: all tests pass, including previous Gate 1/2 contracts.

### Task 2: Gate 3 evaluator and per-arm contracts

**Files:**
- Create: `.omp/tools/restoration-b/gate3.py`
- Test: `.omp/tools/restoration-b/tests/test_gate3.py`
- Report: `.omp/report/2026-12-04/restoration-b/neural-v3-gates.md`

**Interfaces:**
- Consumes: three run directories, locked validation manifest, heldout reports.
- Produces: `candidate_passed(report: dict) -> bool`,
  `build_report(runs_dir: Path) -> dict`, `gate3.py --runs DIR --output PATH`.

- [x] **Step 1: Write failing gate tests**

Assert arm passes only when: model-vs-GT `meanFractionOver2Codes <= 0.005`, `maxCodes <= 8`,
model-vs-degraded `maxCodes <= 4`, heldout `overshootMaxCodes <= 4`, `scene3-dark` fraction `== 0`,
other fractions `<= 0.005`, edge ratio in `[1.01, 1.35]`, and scene4 MAD `<= 1.05`.

- [x] **Step 2: Run tests to verify they fail**

- [x] **Step 3: Implement per-arm evaluator**

Write `gate3.py` to read run metrics and heldout JSON, record `passed` per arm, and set
`candidates` to all passing arms. A failed arm does not suppress siblings.

- [x] **Step 4: Verify gate tests and full suite**

Expected: `test_gate3.py` and full Python suite pass.

### Task 3: Three-arm training and Gate 3 handoff

**Files:**
- Evidence: `.omp/research/20261204-restoration-b-v3/`
- Report: `.omp/report/2026-12-04/restoration-b/neural-v3-gates.md`

**Interfaces:**
- Consumes: Task 1 trainer and Task 2 evaluator.
- Produces: three candidate weights plus the Gate 3 report.

- [x] **Step 1: Run the three arms**

For `clamp-mode` in `zero / gated / constant`, run with locked manifest and baselines,
`--arch base5 --loss l1_highfreq --gradient-weight 0.5 --epochs 25 --steps 100`,
`--batch 16 --patch 128 --lr 5e-4 --seed 7 --patience 10 --val-frames 4 --eval-frames 8
--full-eval --device auto`.

- [x] **Step 2: Evaluate heldout for each arm**

Run `evaluate_heldout.py --dataset dataset-softened-calibrated --probe-cache
<task4-heldout-probe-cache generated with --cas-strength 0.5>` for each run directory.

- [x] **Step 3: Run gate3 and inspect first arm before accepting**

Run `gate3.py`, then check the first arm's train loss/validation progression for divergence before
treating aggregate results as final.

- [x] **Step 4: Write report**

Record per-arm clamp mode, margins, validation ringing, envelope conservation, heldout fractions,
edge ratios, temporal MAD, and candidates. STOP if all three arms fail.

- [x] **Step 5: Handoff only**

Passing arms may enter Gate 3 1:1 strips after user confirmation. Do not write a Metal kernel here.

## Self-Review

- Spec coverage: clamp math, margin modes, gates, locked data, fixed base5/hf0.5, and per-arm
  STOP are all assigned to tasks.
- Type consistency: helper signatures match trainer and evaluator consumers.
- Review focus: each named failure mode has a test or numeric gate.
- No commit steps: R4 requires explicit user authorization per commit.
