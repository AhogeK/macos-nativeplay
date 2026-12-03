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

## 2026-12-03 · Restoration text gate is strong-edge >= off

The as-written "classic >= GT" gate is unmet because GT is sharper than the 8-bit decode; no
denoiser can satisfy it. Option A accepts strong-edge gradients identical to off, full PSNR/SSIM
>= off, 0 ULP, and <1.5 ms. No pre-scale sharpening is added. Task 5 wires Classic with SDR-only,
source-cadence, one-way budget lock, and Off/Classic UI.

## 2026-12-03 · Classic includes the grainless wide-tap deband

The scene3/scene1 comparison showed lower plateau density and low-pass step amplitude with top
1%/5% text gradients equal to off, 0 ULP at strength 0, and <0.73 ms extra GPU. HEVC PSNR improved
(frame 0 29.7263 vs classic 29.7113 and off 29.6976 dB); SSIM is 0.0003 below classic but 0.0016
above off. Scene4 texture is preserved.
Classic therefore composes the bilateral with `debandRGB(applyGrain: false)`; the legacy/offline
mode keeps grain. Residual 8-bit banding remains a Gate A visual check; output-level ordered
dithering is the fallback, not pre-scale grain.

## 2026-12-03 · Gate A is 1080p60 SDR only

The current unit is restoration of the 1080p60 SDR source stream. HDR, 1440p/4K output, and
120 Hz frame generation are later rework; including them in Gate A confounds the result. The
HDR bypass remains in code, but it is not a Gate A item.
