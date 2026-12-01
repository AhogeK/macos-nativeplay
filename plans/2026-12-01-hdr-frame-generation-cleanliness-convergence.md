# Plan: HDR interpolated-frame cleanliness convergence

Date: 2026-12-01 · Status: completed

## Objective

Remove the remaining dirty speckles, seams, and chroma fringes in HDR frame-generated white text and translucent HUD panels while preserving native 10-bit 60 FPS HDR quality, 118–120 FPS frame generation, and no flicker. The three confirmed causes are: a hard `delta <= 12` native/VT switch, `code8 << 8` motion chroma quantization, and full HDR RCAS being applied to 8-bit-derived synthetic frames.

## Affected Files

- `Sources/FramePlanning/FrameGenerationSource.swift`: replace hard native/VT selection with a 4–20 code blend; add edge-preserving chroma dequantization.
- `Sources/PS5Stream/FrameInterpolator.swift`: mark `Output.isInterpolated = true` only for VT synthetic frames.
- `Sources/PS5Stream/Renderer.swift`: propagate the flag through queued/ready frames and reduce fit sharpness to 30% only for HDR interpolated frames.
- `Tests/FramePlanningTests/FrameGenerationSourceTests.swift`: red-first tests for `delta = 12` 50% blend and chroma dequantization.
- `.omp/report/2026-12-01/hdr-frame-generation-cleanliness-convergence.md`: new self-contained report with full diff.
- `.omp/report/index.md`: add one report row.
- `plans/2026-12-01-hdr-frame-generation-cleanliness-convergence.md`: this plan.

## Implementation Steps

1. Confirm current code paths and write red-first tests for the smooth blend and chroma smoothing.
2. Implement the luma/chroma convergence in `FrameGenerationSource.swift`.
3. Add `Output.isInterpolated` and propagate it through `Renderer.swift` to `FitUniforms`; do not alter SDR or native HDR real frames.
4. Run focused tests, full tests, and `git diff --check`; kill every old `PS5Stream` process and rerun `Tools/make-app.sh`.
5. Write the report, update the index, and wait for real-device evidence before any commit.

## Dependencies

- User-provided screenshots `image_dde8c2.jpg` and `image_dde8e0.jpg` and the three code-linked causes are the diagnosis basis.
- Protected commits: SDR `d25cda2`, frame-generation scheduling `e335162`, HDR shader `161be7e`.
- No commit until the user confirms clean HDR frame generation at 118–120 FPS.

## Success Criteria

- Tests cover `delta = 12` producing the exact 50% integer blend and motion chroma averaging within `<= 8` code steps.
- HDR interpolated frames use `sharpness * 0.30`; native HDR and all SDR frames remain unchanged.
- `swift test` is green, `git diff --check` is clean, no old process remains, and the signed app rebuilds.
- A self-contained report with full diff exists and the index links it.

## Outcome

Implemented the 4–20 native/VT blend, edge-preserving chroma dequantization, and HDR synthetic-frame sharpness reduction. Full tests and `git diff --check` passed; stale processes were killed and the signed app was rebuilt. Commit is intentionally withheld until real-device confirmation.
