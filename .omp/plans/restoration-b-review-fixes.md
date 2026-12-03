# Plan: Restoration B review fixes Date: 2026-12-03 · Status: completed

## Objective

Fix the two blocking bugs and three small items from the Task 1–2A code review, then regenerate
Task 2A metrics and an incremental diff for user approval. No commit, push, or Task 3 work.

## Verified facts

- `Sources/PS5Stream/FrameDump.swift:47-50` uses one `bytesPerSample` for both planes, so the
  interleaved CbCr plane copies only half its bytes.
- `Sources/PS5Stream/FrameDump.swift:50` stores the padded CVPixelBuffer stride while
  `FramePlaneCopy.bytes` returns a tight array; `capture(_ frame:)` indexes the tight array with
  the padded stride and can read past its end.
- `Sources/PS5Stream/FrameDump.swift:290-311` reads 10-bit `UInt16` containers without the `>> 6`
  used by `Sources/FramePlanning/FrameGenerationSource.swift:59,109`. The one-shot path at
  `:213,252` has the same gap.
- `Sources/RenderShaders/ClampedCasShaderSource.swift:51-52` squares a negative `sharpenedP`;
  a dark center on a bright edge can be brightened instead of darkened.
- `Sources/PS5Stream/HEVCDecoder.swift:139` creates the token before two buffer-creation guards;
  early return skips `discardPendingStats`.
- `Sources/EnhancementProbe/main.swift:616-625` has no warm-up before CAS timing; `runClearMode`
  does warm up.
- `.research/` was already moved to `.omp/research/`; `early-stop.md:6` is current. Only the
  HEVC GPU row needs a same-run clarity note after rerun.

## Affected files

- `Sources/FramePlanning/FramePlaneCopy.swift`: row memcpy, testable copied-frame model, 10-bit code.
- `Sources/PS5Stream/FrameDump.swift`: use testable copied frame and shared 10-bit decode.
- `Sources/RenderShaders/ClampedCasShaderSource.swift`: clamp `sharpenedP` at zero.
- `Sources/PS5Stream/HEVCDecoder.swift`: create token just before decode submission.
- `Sources/EnhancementProbe/main.swift`: CAS timing warm-up.
- `Tests/FramePlanningTests/FramePlaneCopyTests.swift`: padded biplanar and 10-bit regressions.
- `Tests/FramePlanningTests/ShaderCompileTests.swift`: dark-center CAS regression.
- `.omp/report/2026-12-03/restoration-b/early-stop.md`: regenerated metrics and GPU note.
- `.omp/plans/1080p-restoration-b.md`, `memory-bank/activeContext.md`, `memory-bank/progress.md`:
  status synchronization.

## Steps

1. Write failing tests for real padded 420v copy, 10-bit code shift, and dark-center CAS.
2. Implement the minimal fixes; keep `strength = 0` identity and runtime renderer untouched.
3. Build, run focused tests, then full `swift test`; run boundary and diff checks.
4. Rerun Off / Classic / Classic+CAS on Gate 0 scenes 1–4 and HEVC, plus 30-frame scene4 stability.
5. Recompute metrics with `measure.py`; update `early-stop.md` with the new numbers and same-run
   CAS/clear comparison.
6. Produce an incremental diff and report; wait for commit authorization.

## Risks and non-goals

- Moving copied-frame decoding into `FramePlanning` is only for testability; no rendering behavior
  changes outside frame dumps.
- Regenerated metrics may differ from the first run because of GPU clock variation; report the
  actual measured values and do not reset the GO decision without evidence.
- No model training, no Task 3, no git write.

## Success criteria

- New tests fail on the old code and pass after the fix.
- `swift build`, `swift test`, boundary check, and `git diff --check` pass.
- Task 2A report contains fresh numbers from the fixed shader and a clear GPU-cost explanation.
- User receives an incremental diff and verification summary with no unauthorized commit.

## Outcome

- RED→GREEN regressions cover padded biplanar Cb/Cr copy, ten-bit code shift, and dark-center CAS
  inversion; all focused tests and the full `swift test` pass.
- `swift build`, boundary gate, and `git diff --check` pass.
- Task 2A evidence was regenerated; GO to Task 3 is unchanged. Image metrics on the existing
  fixtures are unchanged; GPU medians now include a same-run clear comparator.
- Incremental and full updated patches are listed in `.omp/report/2026-12-03/restoration-b/early-stop.md`.
- No commit, push, training, or Task 3 work; user approval is pending.
