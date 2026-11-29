# Plan: Freeze forensics fields and persistent watchdog log

Date: 2026-11-30 · Status: completed

## Objective

Implement the expert's freeze-forensics list: slot lifecycle state + held duration, pacer hold state, drawable/visibility and command-buffer status in heartbeat, and an append-only watchdog log that is never rotated. Also statically audit all early-return slot returns and pacer wake paths. Do not rebuild the app bundle while the user is actively playing.

## Affected Files

- `plans/2026-11-30-freeze-forensics-and-watchdog-log.md`: this plan.
- `Sources/FramePlanning/SlotLifecycle.swift`: pure slot phase/held-time model.
- `Tests/FramePlanningTests/SlotLifecycleTests.swift`: red-first tests.
- `Sources/PS5Stream/ReadyTexturePool.swift`: per-slot lifecycle transitions and diagnostics.
- `Sources/FramePlanning/LowLatencyPacer.swift`: expose commit timestamp/hold state for telemetry.
- `Tests/FramePlanningTests/LowLatencyPacerStateTests.swift`: tests for the new exposure.
- `Sources/PS5Stream/Renderer.swift`: mark lifecycle transitions, persist watchdog log, add heartbeat fields.
- `.omp/report/2026-11-30/...`: new expert-facing report (no edits to existing reports).
- `.omp/report/index.md`: index row.

## Implementation Steps

1. Static audit: confirm every early return before `cb.addCompletedHandler` calls `releaseSlot`; confirm pacer hold/no-drawable retries arm a global timer that signals `presentWake`.
2. Write failing tests for `SlotLifecycle` and pacer state exposure; run red.
3. Implement pure helpers; run green.
4. Wire `ReadyTexturePool` transitions and diagnostics; mark phases in `preRender`/`presentReady`.
5. Add append-only `~/Library/Logs/PS5Stream-watchdog.log`; add `no_drawable`, `cbStatus`/`cbError`, `pacerHoldActive`, `slotState` to heartbeat.
6. `swift test` + `swift build` only; no `Tools/make-app.sh` until the user finishes playing.
7. New expert-facing report with findings and open questions; index; clear todos.

## Dependencies

- Existing FramePlanning tests and Stage 0 telemetry.
- User's live session must not be disturbed: no app-bundle rebuild, no log rotation.

## Success Criteria

- Audit documented in new report; no slot leak in early returns.
- Slot phase/held, pacer hold state, no-drawable count, visibility, cb status in watchdog/heartbeat evidence.
- Watchdog log appends and is never truncated by app startup or local smoke.
- Tests/build pass; no commit; existing reports untouched.
## Outcome

- Static audit found no unreturned slot on early-return paths and no missing pacer wake; details in the new expert report.
- Added SlotLifecycle model/tests and per-slot diagnostics in ReadyTexturePool.
- Added pacer committedAt/holdActive exposure/tests; heartbeat now includes slot phase, pacer state, no_drawable and cb status.
- Watchdog now appends to `~/Library/Logs/PS5Stream-watchdog.log` without rotation.
- `swift test` and `swift build` pass; app bundle was not rebuilt while the user was playing; no commit.

## Lessons

- Do not rotate the live log while the user is reproducing; freeze forensics needs an append-only independent file.
- Slot-count telemetry alone cannot distinguish pre-render vs present GPU leaks; phase + held duration is required.
