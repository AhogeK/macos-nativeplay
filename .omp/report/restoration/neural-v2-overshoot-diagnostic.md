# Neural v2 Overshoot Attribution

Date: 2026-12-04 · Status: read-only diagnostic; no retraining or model edits

## Inputs

- Gate 2 run artifacts: `.omp/research/restoration/restoration-b/task4-training-v2/runs/`
- Locked dataset: `.omp/research/restoration/restoration-b/dataset-softened-calibrated`
- Computed artifact: `.omp/research/restoration/restoration-b/task4-training-v2/overshoot-diagnostic.json`
- Validation scope: 32 validation pairs × 16 frames, per-pair `text_roi`, MPS device
- Gate definition in `local_overshoot`: >2 codes inside the reference local 3x3 envelope

## Heldout metrics from existing `heldout.json`

|Run|Clip|Max fraction >2 codes|Max codes|
|---|---|---:|---:|
|base-hf0.5|scene1-hud|0.02309|19.87|
|base-hf0.5|scene2-saturated-ui|0.02369|20.14|
|base-hf0.5|scene3-dark|0.01073|19.21|
|base-hf0.5|scene4-motion|0.03611|17.55|
|base5-hf0.5|scene1-hud|0.02166|16.81|
|base5-hf0.5|scene2-saturated-ui|0.02372|17.40|
|base5-hf0.5|scene3-dark|0.00980|17.54|
|base5-hf0.5|scene4-motion|0.03794|17.19|

The worst fractions are about 3.6–3.8% of the ROI, not a single-pixel outlier.

## Locked validation baselines

|Comparison|Mean fraction >2 codes|Max fraction >2 codes|Max codes|
|---|---:|---:|---:|
|GT vs degraded input|0.1420|0.3670|202.00|
|base-hf0.5 output vs GT|0.0473|0.2154|113.42|
|base5-hf0.5 output vs GT|0.0474|0.2177|112.80|
|base-hf0.5 output vs degraded input|0.0129|0.0700|26.19|
|base5-hf0.5 output vs degraded input|0.0126|0.0698|21.41|

By scene, GT-vs-degraded maxima are `202 / 104 / 23 / 35` codes for hud_text, saturated_ui,
dark_gradient, and motion_vegetation. Model-vs-GT maxima are about `113 / 94 / 24 / 14` codes
for both models.

## Interpretation

- The heldout gate compares model output against the *degraded* local envelope. Perfect GT
  restoration against that envelope is not bounded by 4 codes: on the locked validation set it
  reaches 202 codes with 14.2% mean pixels over 2 codes. Therefore the current hard gate
  inherently penalizes some physically necessary peak restoration on sharp HUD text.
- The model output also has a real ringing component: relative to clean GT, both models put about
  4.7% of ROI pixels outside the GT local envelope, with maxima around 113 codes. This is not just
  a threshold artifact.
- The more comparable validation check, model output vs degraded input, gives maxima `26.19` and
  `21.41` codes, close to the heldout maxima `20.14` and `17.54`. The base5 model is consistently
  lower than base, matching the Gate 2 table.
- The evidence is therefore **mixed**, not "mainly ringing" and not "pure physical peak". It does
  not support declaring the 1x neural line dead solely from this gate, and it does not support
  relaxing the gate without adding a structural clamp.

## Decision implications

- Keep Gate 2 STOP as written: these six weights do not satisfy the accepted hard gate.
- Do not sentence the 1x neural direction to death. A v3 experiment can reuse the locked dataset
  and baselines, but should:
  1. add a differentiable/train-time local clamp and exact inference-time hard clamp;
  2. test envelope margins `m = 0` and `m = 2/219`;
  3. separate physical peak restoration from ringing in the gate design, using GT-vs-degraded and
     model-vs-GT baselines rather than one absolute heldout threshold.
- No model, dataset, gate code, or runtime code was changed for this diagnostic.
