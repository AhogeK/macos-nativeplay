# .omp Working Area

`.omp/` is the single authority for AI working artifacts on `develop`. It is AI-only and must never reach `master`.

## Root

Only `README.md` lives at the root. Every other artifact belongs in a category directory.

## Categories

- `plans/`: active implementation plans. Historical plans go to `plans/archive/`.
- `design/`: active design documents. Superseded designs go to `design/archive/`.
- `report/`: investigation and review reports, with `README.md` as the report index. Raw history goes to `report/archive/`.
- `research/`: raw research evidence and generated probes; `research/archive/` holds durable memos.
- `tools/`: AI-only helper scripts and training tools.
- `requirements/`: requirement drafts by date.
- `delivery/`: delivery records.
- `qa/`: manual QA notes and visual decision queues.

## Naming

- Plans: `plans/<feature>-plan.md`, no date unless the plan is explicitly date-bound.
- Reports: `report/<YYYY-MM-DD>/<topic>.md`.
- Archives: `report/archive/<YYYY-MM-DD>/<topic>.md` or a flat dated file.
- Design and requirement files use descriptive names, not status suffixes.

## Authority

- Long-lived project truth: `memory-bank/`.
- Engineering decision record: `memory-bank/state/decisions.md`.
- Work execution record: `.omp/plans/` and the matching archive.
- Raw evidence: `.omp/report/` and `.omp/research/`.

An index is required for every archive cluster. A stale index is worse than no index; validate links before finishing.
