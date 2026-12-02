# Plan: Fixed 60→120 Frame Generation

Date: 2026-11-28 · Status: in-progress

## Objective
Remove all game-FPS and display-refresh inference from frame generation. The transport is always 1080p60; the explicit mode always requests interpolation because the underlying game may be 30 fps even on a 60 Hz display. Still scenes duplicate the real frame to hold the display cadence without VT work. A 120 Hz display exposes the generated frame; a 60 Hz display still benefits from inserting an in-between for a 30 fps game.

## Affected Files
- `Sources/FramePlanning/FrameGenerationPlan.swift`: return `.duplicate` for still scenes and `.generated` for every other transport frame; display refresh never gates generation.
- `Sources/FramePlanning/FramePlacement.swift`: route `.duplicate` as pass-through; preserve the one-slot mailbox and bounded pair policy.
- `Sources/PS5Stream/FrameInterpolator.swift`: emit still duplicates without VT; tighten soft deadline to 20 ms; preserve mailbox real frames before overwrite.
- `Sources/PS5Stream/Renderer.swift`: do not skip VT based on display refresh; queue limit 4 for `.fps120`; squeeze threshold refresh-rate relative.
- `Sources/PS5Stream/FrameCadence.swift`: keep repeat/still metadata only; never gate generation.
- `Sources/PS5Stream/main.swift`: CLI value and help.
- `Sources/PS5Stream/SettingsPanel.swift`: UI labels.
- README and `docs/implementation-report-2026-11-28.md`: document 3:1 cadence tradeoff, 120 Hz budget, review fixes, and residual risks.
- Tests: planner, placement, simulation, and drop-path expectations.

## Implementation Steps
1. Add failing tests for still duplicate and mailbox preservation; confirm RED.
2. Implement `.duplicate` decision and emission without VT.
3. Skip VT on ≤60 Hz displays; tighten deadline to 20 ms.
4. Change `.fps120` queue limit to 4 and make squeeze refresh-rate relative.
5. Update docs/plan/report, then verify with focused tests, release build, app bundle, and deterministic playback.

## Dependencies
- SwiftPM, sourcekit-lsp, macOS 26+ VideoToolbox interpolation.

## Success Criteria
- No `gameFPS`, unique-distance, or phase-skip logic controls generation.
- No `gameFPS`, unique-distance, phase-skip, or display-refresh logic controls generation.
- In `.fps120`, every non-still transport frame requests VT; still scenes emit two real frames and zero VT requests.
- A 60 Hz display still submits VT; a 30 fps game gets an in-between inserted between real frames.
- A 120 Hz display presents every beat when generated frames are available.
- Mailbox overwrite emits the active real frame and the old mailbox real frame before parking the newest frame.
- VT soft deadline is 20 ms; `squeeze` uses half the target frame interval.
- Queue limit is 4 (two complete pairs); all focused tests, release build, and app bundle pass.
