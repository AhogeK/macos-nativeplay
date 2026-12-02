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

## 2026-12-02 · Dependency updates are checked, not auto-pulled

`Tools/make-app.sh` reports chiaki-ng and Homebrew drift but never updates. Static libraries must be
rebuilt for `minos 26.0`; the host macOS may be latest, while the app deployment target is 27.0
because only macOS 27 is available for validation. This keeps packaging reproducible and avoids
claiming an untested runtime.

## 2026-12-02 · Minimum macOS raised to 27

The project has no macOS 26 test product, so macOS 26 support cannot be claimed. The app now
requires macOS 27.0 in `Package.swift` and `LSMinimumSystemVersion`; CI uses the `xcode-27` runner.
The vendored static libraries remain at `minos 26.0`, which is compatible with the higher app
minimum.

## 2026-12-02 · Restoration primitives land before live activation

Phase A shader primitives and the compile test land without activating the live path; `Classic`
keeps the legacy deband path. The new branch is activated only after Task 4 records the strength-0
residual and GPU cost and Task 5 adds the one-way budget lock. This keeps an unmeasured filter off
the live path.
