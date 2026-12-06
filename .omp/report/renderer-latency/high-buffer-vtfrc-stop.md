# High-buffer VTFRC hard stop

Date: 2026-12-05 · Branch: `develop` · Status: STOPPED

## Decision

Stop the high-buffer VTFRC branch. Do not add more compensation to this mode.

The runtime and stabilization work was uncommitted on `develop`. The user's final live run passed the
engineering gates but failed visual acceptance: motion still produced judder, ghosting, and severe
banding. This is now recorded as an architecture/quality ceiling, not a pacing bug.

## Evidence

- Pause protection worked: after hide/show the log showed `render: paused`, pool `10/9/1/8`, and no
  `source pool exhausted`.
- Cadence was locked: `shown 119–120 fps`, `present gap p10/p50/p95 8.3/8.3/8.3 ms`, `skipped 0`.
- Despite that, motion remained juddery with ghost trails; banding was still obvious.
- Interpretation: VTFRC interpolation quality and the 8-bit RGhA bypass of the Classic 420v path are
  the remaining causes. Display pacing is no longer the blocker.

## Rollback

- Tracked high-buffer runtime files were restored to `HEAD` (`a149d3d`).
- Untracked high-buffer source/tests/plans/reports were deleted from the worktree.
- Backup kept outside the repository: `/tmp/ps5stream-high-buffer-rollback-20261205-115227`
  (`worktree.patch` and `untracked.tar.gz`).
- No commit or push was performed.

The two suggested low-level improvements (audio player-timeline scheduling and the
`CAMetalDisplayLink` cadence path) were not kept in the worktree; this preserves a clean `develop`
baseline. They remain available in the temporary backup and need explicit reintroduction.

## Next work

- 60 Hz Low latency: keep the existing low-latency decode path, apply the verified
  `CAMetalDisplayLink` cadence mechanism, and remove the VSync tail latency.
- Original 120 Hz LLFI: accept the measured throughput ceiling; govern frame-pair backlog so an
  over-budget frame falls back cleanly instead of building a queue and juddering.
- Do not reintroduce high-buffer VTFRC without a new explicit decision.
