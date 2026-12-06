# AI Engineering Implementation Plan

Date: 2026-12-02 · Status: active · Design: `.omp/design/workflow/ai-engineering-design.md`

## Scope

Implement the accepted AI engineering design on `develop`. No git writes and no product code changes.

## Steps

1. **Create the rule and memory layer**
   - Write `AGENTS.md` as a behavior contract with R1–R22, following the sibling rulebook style.
   - Write `memory-bank/index.yaml`, timeline files, `domains/README.md`, and `archive/README.md`.
   - Write six five-file domain packs under `memory-bank/domains/`.

2. **Create the working-artifact authority**
   - Write `.omp/README.md`.
   - Replace `.omp/report/index.md` with `.omp/report/README.md`.
   - Create indexes for `.omp/plans/`, `.omp/design/`, and `.omp/report/archive/`.

3. **Create the executable gate**
   - Write `.omp/tools/check-ai-boundary.sh`.
   - Make it check branch boundary, public references, memory shape, index paths, and report links.

4. **Migrate historical AI content**
   - Move root `plans/**` into `.omp/plans/archive/`.
   - Move `docs/superpowers/specs/**` into `.omp/design/archive/`.
   - Move `docs/superpowers/plans/**` into `.omp/plans/archive/`.
   - Move `docs/expert-handoff-2026-11-28.md` and `docs/implementation-report-2026-11-28.md` into `.omp/report/archive/2026-11-28/`.
   - Move `docs/learnings/**` into `.omp/research/archive/`.
   - Move superseded `.omp/report/2026-12-01/**` and earlier dated report trees into `.omp/report/archive/` where needed.

5. **Condense and delete**
   - Distill HDR, frame-generation, latency, stream-mode, and branch-boundary conclusions into `memory-bank/domains/`.
   - Delete duplicated full-diff reports and recoverable large screenshots.
   - Remove empty `docs/` and root `plans/`.

6. **Verify**
   - Run `.omp/tools/check-ai-boundary.sh`.
   - Run `git diff --check`.
   - Check that no active report index link is broken.
   - Confirm no product source or test file changed.

## Acceptance

- Design success criteria are met.
- The working tree contains only AI-structure changes.
- The final response names the exact checks run and their results.
- No commit or push is performed.
