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

## 2026-12-03 · Reject Task 4A neural export (superseded 2026-12-04)

Route 1 required a measured win over Off and Classic+Clamped CAS before spending the fp16 budget.
Nine converged models stayed below Off in the shared 8-bit SDR probe domain (best 38.8822 dB vs
Off 39.3772 dB; CAS 39.0474 dB) and below CAS on text ROI edge gradient. Base and wide Charbonnier
passed the written held-out gates; tiny failed overshoot and wide showed a scene1 MAD of 1.154.
Keep Classic + Clamped CAS as the Task 5 baseline and do not export these weights.

## 2026-12-04 · Keep the route at 1080p 1x Native

Fixed 1440p/4K intermediates are not super-resolution and add a second compositor resample when a
macOS window changes size. The main line is 1080p 1x source restoration with controlled sharpening.
Existing scaling code stays in place and untouched until a separate decision opens that scope.

## 2026-12-04 · Withdraw Task 4A rejection

The absolute `encode_probe_luma` adapter lost 0.593 dB on an effectively identity checkpoint.
The corrected comparison applies the encoded model-minus-degraded delta to the probe-derived Off
reference. Validation selection must span all QP bands before any future retrain.

## 2026-12-04 · Terminate the 1x lightweight CNN path

Clamp-First v3 showed that zero-clamp output remains inside the degraded 3x3 envelope, while the
absolute GT-envelope ringing gate also fails for Off and CAS before the model acts. In 1:1 heldout
strips `clamp-zero` has no visible quality step over `Classic+CAS`; it adds only `1.8%–3.3%` edge
gradient. Gated/constant reach the 4-code wall and fail heldout overshoot. Stop neural training,
do not relax the gate, and do not build a Metal fp16 kernel. Keep the verified CAS runtime at
persisted strength `0.0`.

## 2026-12-04 · Stop the conservative temporal fusion path

A user-approved offline probe aligned up to three earlier luma frames on four real 30-frame PS5
clips and clamped fusion to the current 3x3 envelope. Overshoot stayed at zero and temporal MAD
fell, but edge gradient was only `0.870–0.944` of Classic+CAS and 1:1 strips showed no visible
crispness gain. Stop this path; do not start temporal training, Metal compute, or a capture-card
workstream from this evidence.

## 2026-12-04 · Make Clamped CAS an explicit option

The hidden strength slider plus `C` transient bypass looked inactive at the default. A permanent
four-level popup is clearer; `C` toggles Off to the last non-zero level and persists the result.
Activation still requires Native + effective Classic + SDR, and no new Restoration mode was added.
README and the settings note use the same level names and keyboard behavior.

## 2026-12-04 · Enforce clean commit boundaries

`f62edd7` mixed AI-only and public paths, which blocks direct cherry-pick to `master`. A staged-path
guard and local pre-commit hook now fail any mixed commit. Repair the history and sync public
changes only; keep AI reports, plans, scripts, and memory on `develop`.

## 2026-12-08 · CAS is internal telemetry state

The renderer passes `render.x = 0` in both present paths and the shader only runs CAS above
`0.001`, so a stored CAS level cannot change the rendered image. Do not rewire it into the render
path on a UI-label fix. The user-facing row and `C` shortcut are removed because they only changed
recorded state. Persistence keys and level names remain internal. Any future visual CAS change needs
its own measured A/B gate because earlier CAS work showed weak visual gain and higher GPU cost.

Settings popups open below their button through `BelowPopUpButton` and `SettingsSurfacePolicy`;
AppKit default selected-item alignment could cover the row above.

## 2026-12-04 · Approve revised Gate A only

The AI perceptual path may proceed only through Gate A: full 1920x1080 graph timing on MPSGraph and
Core ML, plus a bounded photoreal 1x weight search. A heavy photoreal model is an offline ceiling
probe only. L1 + LPIPS + PatchGAN training, runtime wiring, and app code are not approved. Gate B
drops raw motion MAD <= 1.05; static MAD stays hard, and motion uses flow-warped MAD plus 60 fps
visual boiling arbitration.

## 2026-12-04 · Gate A result

Full 1080p Gate A is complete. MPSGraph GPU passes at 5x24 and 6x24; Core ML passes none. The only
clean photoreal/game 1x runtime-shape weight is GameSmooth 24x8, but its measured shape misses the
strict p50 threshold and its training domain is anti-alias clean-up rather than TAA/compressed PS5
restoration. Gate B and any training remain separate decisions.

## 2026-12-04 · Stop before perceptual training

The heavy photoreal 1x ceiling probe is complete. Neither `1x-SuperScale_SPAN` nor
`1xDeH264_realplksr` gives a clean visible improvement over `Classic+CAS` on four real PS5 heldout
clips, and `DeH264` has the worst coarse motion MAD. Combined with Gate A, MPSGraph only passes at
5x24/6x24 and Core ML fails. Do not start `5x24` LPIPS/PatchGAN training, do not relax the p50 gate
for GameSmooth, and do not add an AI runtime option or Metal kernel from this evidence.
## 2026-12-05 · Dynamic viewport scaling without fixed tiers
The renderer maps the 1080p source directly to exact window backing pixels in one final pass.
No 1440p/4K intermediate and no default MetalFX path. CAS steps in source texels and bypasses
on downscale. No cap until the full-screen 4112x2580 gate is measured.

## 2026-12-06 · Ship v0.3.0 exact-pixel scaling

Fixed 1440p/4K tiers are replaced by exact backing-pixel drawables and Fit/Zoom/Stretch mapping.
SDR upscale uses FSR1 EASU+RCAS with RCAS SDR dither; HDR upscale uses EWA Lanczos, and downscale
uses bilinear present. Clamped CAS level is stored but no longer participates in rendering.
The user accepted the visual result after confirming that banding was gone. The direct FSR1 scale
can exceed AMD's documented 4x area range; keep it as an explicit accepted experiment, not a new
general policy. Do not add MetalFX or a resolution cap without a new measured gate.
