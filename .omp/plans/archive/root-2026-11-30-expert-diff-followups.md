# Plan: expert diff follow-ups

Date: 2026-11-30 · Status: completed

## Objective

Apply the expert review of the uncommitted Stage 2 diff: generation-safe slot lifecycle, non-lazy ready pool, at-most-one-ready frame in both modes, correct no-drawable retry, commit-timestamp ordering, and IRAP gating after decoder session rebuild.

## Affected Files

- `Sources/FramePlanning/ReadySlotRing.swift`: `giveBack` returns whether the generation was accepted.
- `Tests/FramePlanningTests/ReadySlotRingGenerationTests.swift`: stale/duplicate return tests.
- `Sources/PS5Stream/ReadyTexturePool.swift`: generation guard in `transition`, lifecycle update only on accepted give-back.
- `Sources/PS5Stream/Renderer.swift`: `let readyPool`, unified ready-depth guard, no-drawable drop/retry, commit marks before `cb.commit()`.
- `Sources/FramePlanning/DecoderRecoveryPolicy.swift`: IRAP gate state.
- `Tests/FramePlanningTests/DecoderRecoveryPolicyTests.swift`: gate tests.
- `Sources/PS5Stream/HEVCDecoder.swift`: NAL IRAP detection, gate, rebuild callback.
- `Sources/PS5Stream/StreamClient.swift`: forced keyframe request callback.
- `.omp/report/2026-11-30/stage2-baseline-diff-for-expert-review.md`: regenerate diff after fixes.

## Implementation Steps

1. Ring generation return + tests; pool guards.
2. `readyPool` `let`; ready depth 0 in both modes; no-drawable dropped/retry.
3. Move `markCommitted`/`markPresentCommitted` before `cb.commit()`.
4. Decoder `awaitingKeyframe`: skip non-IRAP frames after rebuild; clear on IRAP; force keyframe request.
5. `swift test`, `swift build`; regenerate expert diff report.
6. Clear todos.

## Success Criteria

- Stale generation cannot mutate a new slot's lifecycle or free list.
- Both pacing modes keep at most one ready frame; no-drawable increments `dropped` and retries while pending exists.
- No completion handler can observe a zero commit timestamp.
- After `-12909` rebuild, P frames are skipped until the next IRAP; a forced keyframe is requested.
- Tests/build pass; diff report refreshed; no commit.
## Outcome

- `ReadySlotRing.giveBack` now returns whether the generation was accepted; `ReadyTexturePool.giveBack` updates lifecycle only on acceptance; `transition` checks generation.
- `readyPool` is a non-lazy `let`; both modes require `readyDepth == 0`; capacity stays 2 for one present spare.
- No-drawable path increments `dropped` and retries when `ready` or `pending` remains.
- `markCommitted`/`markPresentCommitted` run before `cb.commit()`.
- Decoder rebuild now gates on IRAP, skips non-IRAP frames, and force-requests a keyframe.
- `swift test` and `swift build` pass; expert diff report regenerated; no commit.
