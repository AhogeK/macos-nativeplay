# Decisions

## 2026-12-02 · Tree-clean master/develop split

Chosen to preserve history and the existing tag. `master` is a tree-clean human-facing branch; `develop` keeps AI
artifacts. Old reachable commits still contain AI paths. This is an accepted tradeoff.

## 2026-12-02 · No history rewrite

Rewriting pushed history would invalidate the existing tag and increase release risk. Not chosen.

## 2026-12-02 · One AI truth system

`AGENTS.md`, `memory-bank/`, and `.omp/` are the only AI structure. Root `plans/` and `docs/` are retired as truth
systems and moved to archives.

## 2026-12-02 · No repository skill catalog

Use host-provided skill discovery. A `SKILL_GRAPH.md` would duplicate machine-local state and rot quickly.

## 2026-12-02 · Separate modes instead of combined low-latency interpolation

Low Latency suppresses frame generation. Frame Generation accepts VT pairing latency and is not advertised as a
minimum-latency path. This avoids a state conflict that cannot be satisfied honestly.

## 2026-12-02 · HDR static bypass over transfer-tag rewiring

Static text flicker is addressed by suppressing VT alternation for near-static frames with hysteresis. Re-attaching PQ
transfer tags is not the primary fix because Apple’s documented contracts do not promise that semantic.
