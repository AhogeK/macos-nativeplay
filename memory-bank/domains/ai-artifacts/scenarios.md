# AI Artifacts · Scenarios

## New implementation plan

Write `.omp/plans/<feature>-plan.md`. Do not create a root `plans/` file or a new `docs/` plan.

## New design

Write `.omp/design/<topic>-design.md`. Promote accepted decisions to `memory-bank/decisions.md`.

## New investigation report

Write `.omp/report/<YYYY-MM-DD>/<topic>.md` and update `.omp/report/README.md` in the same round.

## New durable knowledge

Write or update the owning domain pack. Do not append durable facts to a report.

## Preparing a master cherry-pick

Classify every changed path. Cherry-pick only non-AI commits. Run `Tools/check-ai-boundary.sh` against the resulting
tree.

## Large superseded report

Promote the final conclusion into a domain file, move the raw report to `.omp/report/archive/`, and delete recoverable
embedded diffs or screenshots.

## Broken archive link

Fix `.omp/report/README.md` or the owning archive index immediately. Do not leave dead pointers.
