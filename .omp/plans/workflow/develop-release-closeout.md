# Plan: Dynamic scaling release closeout — 2026-12-06 · Status: completed

## Outcome

- develop commits: `3c9c802` runtime, `769a261` docs, `6a3ed5c`/`c88d783`/`cfe669a` AI structure,
  `0f2c302` version, plus AI archive completion commits.
- master cherry-picks: `54ee413` runtime, `055d460` docs, `e26149b` version. Public tree matches
  develop for `README.md`, `Sources`, `Tests`, `.github`, `Package.swift`, `Tools`, `assets`, `patches`, `vendor`.
- Both branches passed full tests and packaging; master contains no AI-only path.
- Tag `v0.3.0` is on master's synced tip. Push and final clean-state verification follow this note.
- User visual acceptance was recorded: no banding in the active scene; FI delta remains a documented caveat.

## Objective

Close the dynamic viewport scaling / FSR1 / EWA work on `develop`, sync only non-AI commits to `master`,
cut a version, push both branches and the tag, and leave every branch clean.

## Affected files

- `README.md` — final user-facing docs, troubleshooting, source layout, version policy.
- `AGENTS.md` — version/tag boundary rule.
- `Sources/**`, `Tests/**` — runtime code and tests, committed as one coherent renderer feature.
- `.omp/plans/renderer-latency/**` — close plan statuses with measured outcomes.
- `.omp/report/renderer-latency/dynamic-viewport-scaling/**` — evidence album.
- `memory-bank/state/**`, `memory-bank/cross-cutting/**`, `memory-bank/domains/**` — live conclusions.
- `.omp/**` — category taxonomy reorg already present in the worktree.

## Commit order on develop

1. `feat(renderer)`: all runtime `Sources` + `Tests`; one coherent direct-pixel scaling/upscaler change.
2. `docs`: `README.md` behavior, settings, troubleshooting, layout corrections.
3. `chore(ai)`: `.omp/` and `memory-bank/` category taxonomy reorg plus `AGENTS.md`/`SKILL_GRAPH.md` path refs.
4. `docs(ai)`: plan/report/memory closeout content for dynamic scaling, EWA, FSR and banding.
5. `chore(release)`: version policy update only; must be later than all runtime code commits.

## Sync and release

- Cherry-pick only commits 1, 2 and 5 onto `master`, one SHA at a time.
- Run `.omp/tools/check-ai-boundary.sh` before cherry-picks and after landing on `master`.
- Tag `master` with the milestone version only after public-tree parity is verified.
- Push `develop`, `master`, and the tag; verify clean status on both branches; return to `develop`.

## Gates

- Focused and full tests pass after the last code change.
- `Tools/make-app.sh` packages the final code.
- No secret-like string in staged diffs.
- `git diff --check` passes.
- No AI-only path appears in `git show --name-only` for any cherry-picked commit.
- User-visible docs match the runtime settings and modes.

## Success criteria

- User reports no banding in the active scene; visual acceptance recorded, not invented.
- develop and master are clean and pushed; tag exists on master's synced tip.
- Final working branch is `develop`.
