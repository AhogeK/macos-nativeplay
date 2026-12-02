# Active Context

## 2026-12-02 · AI engineering branch

The current task is to turn `develop` into a disciplined AI engineering branch. Research compared `../ctt-server`,
`../ctt-web`, and `../code-time-tracker`. The accepted design is `.omp/design/ai-engineering-design.md`; the execution
plan is `.omp/plans/ai-engineering.md`.

## Current direction

- Replace scattered `docs/`, root `plans/`, and iterative reports with `AGENTS.md`, `memory-bank/`, and `.omp/`.
- Keep raw evidence in dated archives under `.omp/report/archive/`.
- Promote durable conclusions into domain packs.
- Add `Tools/check-ai-boundary.sh` as the executable gate.
- Dependency updates follow `memory-bank/techContext.md`; packaging reports drift but never auto-pulls.
- Minimum macOS is 27.0; CI uses `xcode-27`. Host macOS may be newer.

## Known prior findings

- Low Latency and Frame Generation were previously conflated in the UI and renderer. Separate, honest modes are the
  chosen direction.
- Frame generation has inherent VT pairing and queue latency; it cannot be presented as a latency reducer.
- HDR static text flicker was linked to alternating 8-bit proxy and native 10-bit presentation. A static bypass with
  hysteresis is the recommended class of fix.
- SDR frame-generation latency did not improve from threshold-only changes; front-end queue and pairing latency remain
  the likely causes.

## Current uncertainty

- Whether the currently checked-out product code includes every historical fix described in archived reports must be
  verified from source before any product claim.
- No new product behavior is authorized in this AI engineering round.
