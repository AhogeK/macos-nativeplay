# Design: Clamp-First v3 1x Neural Restoration

Date: 2026-12-04 · Status: draft

## Intent

Gate 2 produced a real positive signal: all six models beat Off and Classic+Clamped CAS on
same-domain PSNR and edge gradient, but every run failed local overshoot. Attribution showed two
separate causes: perfect GT restoration already violates a degraded-relative 4-code envelope, and
the models also ring against clean GT. The next experiment must constrain the output structure
before raising edge gain, without rebuilding the locked dataset or rewriting the runtime.

## Goals

- Keep Gate 2 STOP; do not release v2 weights to Gate 3.
- Reuse `dataset-softened-calibrated` and `task4-baselines-softened-calibrated` unchanged.
- Add a local 3x3 envelope clamp whose training forward path exactly matches inference.
- Compare three clamp strategies at fixed `base5` and `gradient-weight = 0.5`.
- Separate physical peak restoration from true ringing in the acceptance gates.
- Pass candidates only into Gate 3 visual arbitration; no Metal kernel in this design.

## Non-goals

- No dataset rebuild, no new source shots, no new QP bands.
- No architecture or high-frequency-weight sweep; no `-loss` redesign beyond the clamp penalty.
- No renderer, shader, or app-runtime change.
- No commit or push until the user explicitly authorizes it.

## Constraints

- Model: `base5` = five total 3x3 convolutions including the 1-channel output head, 24-channel body.
- Training: `--gradient-weight 0.5`, locked manifest and baselines, 25 epochs x 100 steps.
- Normalized limited luma is `(code - 16) / 219`; `4 / 219` equals 4 codes.
- Local envelope must match Metal edge-clamped 3x3 min/max semantics.
- Hard heldout overshoot limit remains `<= 4.0` codes against degraded input.
- AI artifacts stay under `.omp/` and `memory-bank/`.

## Approaches

1. Stop 1x neural. Rejected: Gate 2 shows consistent PSNR and edge gains over CAS.
2. Lower high-frequency weight and add an overshoot hinge only. Deferred: it cannot structurally
   guarantee the hard gate on out-of-distribution frames; useful later as a no-clamp ablation.
3. Clamp-first residual head with train/inference-identical hard clamp. Accepted: it bounds
   degraded-relative overshoot by construction while preserving the learned 9x9/11x11 context.

## Clamp-first design

### Local envelope

For input `x` and the full raw prediction `raw = x + head(body(x))`, compute the local envelope
with replicate padding:

```python
x_pad = F.pad(x, (1, 1, 1, 1), mode="replicate")
lo = -F.max_pool2d(-x_pad, 3, stride=1, padding=0)
hi = F.max_pool2d(x_pad, 3, stride=1, padding=0)
```

Zero padding is not equivalent at the border: for `-x` it makes `lo = 0` in the one-pixel ring.
Replicate padding matches the planned Metal edge-clamped addressing.

### Margin strategies

Three runs only:

|Name|Margin|Purpose|
|---|---:|---|
|`clamp-zero`|`m_eff = 0`|Same safe envelope as CAS; tests whether base5 context beats CAS inside it.|
|`clamp-gated`|`(4/219)*smoothstep(0.04,0.18,hi-lo)`|High-contrast peaks only; darks stay 0.|
|`clamp-constant`|`m_eff = 4/219`|Ungated ablation to show why contrast gating protects `scene3-dark`.|

### Train and inference alignment

Training forward:

```python
raw = x + self.head(self.body(x))
clamped = torch.clamp(raw, lo - m_eff, hi + m_eff)
out = raw + (clamped - raw).detach()
```

This is a straight-through estimator: forward is exact hard clamp, backward flows through `raw`.
Inference uses the same `torch.clamp` path and does not add `x` again. Add penalty:

```python
0.05 * (F.relu(raw - (hi + m_eff)).mean()
        + F.relu((lo - m_eff) - raw).mean())
```

The penalty keeps `raw` from drifting permanently outside the envelope; it does not soften the
forward clamp.

### Validation gates

Synthetic validation set with clean GT:

- `local_overshoot(model, GT)`: `meanFractionOver2Codes <= 0.005` and `maxCodes <= 8`.
- `local_overshoot(model, degraded)`: `maxCodes <= 0` for `clamp-zero`, `<= 4.0` otherwise.
- Model edge gradient must exceed CAS and remain below GT.
- Fraction metrics stay on the existing `2/255` threshold for Gate 2 comparability; `maxCodes`
  and margin `m` stay on the 219-code limited-luma scale (`4/219 = 4 codes`).

Heldout clips without clean GT:

- `overshootMaxCodes <= 4.0` against degraded input.
- `scene3-dark.overshootFractionMax == 0.000`.
- Other three clips `overshootFractionMax <= 0.005`.
- Keep `edgeModelVsOff >= 1.01`, `edgeModelVsOff <= 1.35`, and `scene4 temporal MAD <= 1.05`.

## Outputs

- Three run directories under `.omp/research/20261204-restoration-b-v3/runs/`.
- A gate report `.omp/report/2026-12-04/restoration-b/neural-v3-gates.md`.
- Passing weights are reported per arm; the experiment is global STOP only if no arm passes.

## Builder latitude

- Exact helper names and file placement are left to the implementation plan.
- Test fixture sizes are left to the plan, but assertions must use the exact numeric contracts above.
- If `clamp-gated` fails the dark-scene zero-fraction gate, mark that arm STOP without relaxing it;
  other arms may still pass independently.

## Builder-check decisions

- Full prediction is clamped, not the residual alone; otherwise `x + residual` would not be bounded.
- Replicate padding replaces zero padding for exact Metal edge semantics.
- Overshoot fraction threshold is frozen for comparability; only hard clamp bounds use 219 codes.
- Gate outcomes are per arm; global STOP requires all three arms to fail.
