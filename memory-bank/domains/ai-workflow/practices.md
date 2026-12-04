# AI Workflow · Practices

## Memory update

Read the target file before editing. Append or replace with a unique local anchor. Confirm with `git diff -- <file>`
that no neighboring entry changed.

## Git authorization self-check

Before any git write, confirm the current user turn contains an explicit action word and the named scope. If any check
is uncertain, stop.

## Cherry-pick preparation

List commits created in this round, classify each path as AI-only or non-AI, and cherry-pick only non-AI commits. Verify
the resulting tree with `.omp/tools/check-ai-boundary.sh`.

## Staged commit boundary

Before committing, stage one path class only: AI-only (`AGENTS.md`, `SKILL_GRAPH.md`, `memory-bank/**`,
`.omp/**`) or public. Use `.omp/tools/git-hooks/pre-commit` as the local hook path; the guard rejects
mixed staged sets. Do not disable it to bundle changes; split the commit instead.

## Verification scaling

- AI structure only: `.omp/tools/check-ai-boundary.sh` and `git diff --check`.
- Swift logic: focused tests, then caller tests.
- Packaging: `Tools/make-app.sh`.
- UI behavior: inspect the real surface.

## Closeout

Update memory, clear the task list, remove temporary files, and report one structured summary. Do not paste raw gate
output.
