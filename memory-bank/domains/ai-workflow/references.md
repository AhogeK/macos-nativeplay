# AI Workflow · References

## Key paths

- `AGENTS.md` — binding policy.
- `memory-bank/index.yaml` — locator.
- `memory-bank/state/decisions.md` — accepted decisions.
- `.omp/tools/check-commit-boundary.sh` — staged AI/public mix guard; fails mixed commits.

## Rule map

- R1 session start: `AGENTS.md`.
- R2 branch boundary: `memory-bank/domains/ai-artifacts/`.
- R3 git writes: `AGENTS.md` and this domain’s `practices.md`.
- R4 fact sources: this domain’s `principles.md`.
- R5 progressive disclosure: `memory-bank/domains/README.md`.

## Commands

- `.omp/tools/check-ai-boundary.sh`
- `.omp/tools/check-commit-boundary.sh`
- `swift test`
- `Tools/make-app.sh`

Commands are snapshots. Confirm availability and meaning before relying on them.
