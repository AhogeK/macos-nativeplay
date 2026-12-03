# AI Workflow · Meta

## Boundary

This domain owns agent behavior inside the repository: session start, the binding `AGENTS.md` rulebook, memory
maintenance, git authorization, verification shape, reporting, and cleanup.

## Owned paths

- `AGENTS.md`
- `memory-bank/index.yaml`
- `memory-bank/domains/ai-workflow/**`
- `.omp/tools/check-ai-boundary.sh`

## Reading order

`meta.md` → `principles.md` → `scenarios.md` → `practices.md` → `references.md` → `AGENTS.md`.

## Verification baseline

Checked 2026-12-02 against `AGENTS.md` R1–R22, `memory-bank/index.yaml`, and the accepted design.

## Known drift

None known after this migration.

## Unconfirmed

Any harness-specific hook behavior is unconfirmed. Verify with the current host before relying on it.
