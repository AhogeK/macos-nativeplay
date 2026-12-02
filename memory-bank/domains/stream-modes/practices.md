# Stream Modes · Practices

## Change protocol

1. Read `StreamMode.swift`, `SettingsPanel.swift`, `Renderer.swift`, and `FrameGenerationPlan.swift`.
2. Write the intended contract in `.omp/plans/`.
3. Update all mode consumers in one change.
4. Run focused tests and the app build.
5. Update this domain and `activeContext.md`.

## Verification

- Enumerate every mode in settings and renderer.
- Confirm no public doc references an AI-only file.
- Confirm a selected mode has exactly one active presentation strategy.
- If behavior was observed by the user, treat the observation as ground truth and re-check the code path.
