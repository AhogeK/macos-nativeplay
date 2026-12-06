# Plan: Consolidate AI artifacts under `.omp`

Date: 2026-12-03 · Status: completed

## Objective

Honor the new R23 boundary: all AI artifacts live under `.omp/`, except the separate `memory-bank/`
knowledge module. Remove scattered AI roots created by skills/harness and keep `master` clean.

## Affected files

- Move: `.omp/research/*` → `.omp/research/*` (2.7 GB ignored raw evidence).
- Move: `.omp/tools/relight/`, `.omp/tools/gen-fsrcnnx.py`, `.omp/tools/hdr-idle-watchdog.sh`,
  `.omp/tools/check-ai-boundary.sh` → `.omp/tools/`.
- Remove: `.superpowers/` (only a scratch `.gitignore` remains after prior workspace cleanup).
- Edit: `.gitignore`, `AGENTS.md`, `.omp/README.md`, boundary checker, AI docs/reports/plans,
  `memory-bank/`, and generated-source comments that name the old tool path.
- Keep: `Sources/`, `Tests/`, non-AI `Tools/*`, `memory-bank/`, `.omp/`.

## Steps

1. Inventory roots and write this plan.
2. Move raw research into `.omp/research/`; move AI tools into `.omp/tools/`; delete `.superpowers/`.
3. Rewrite path references in AI text files and public generated-source comments.
4. Update `.gitignore`, `.omp/README.md`, `AGENTS.md` R3/R22/R23, and boundary checker.
5. Verify no AI root outside `.omp`/`memory-bank`; run boundary, diff, line-length, and build checks.

## Success criteria

- No `.research/`, `.superpowers/`, root `plans/`, or root `docs/` AI content remains.
- No AI-only tool path remains under public `Tools/` or is referenced from public sources/docs.
- `.omp/tools/check-ai-boundary.sh` (after move) passes; `git diff --check` passes; build/tests pass.
- No commit or push is made without explicit current-turn authorization.

Outcome: `.research/` and `.superpowers/` removed; AI tools moved to `.omp/tools/`; 40 text files
repointed; old AI tool references removed from public source comments. Boundary, diff check, and
`swift test` pass. No commit or push was made.
