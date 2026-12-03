# Task 5 — Renderer wiring (2026-12-03)
Complete change inventory, full code diff, evidence, and open options:
`.omp/report/2026-12-03/restoration-a/task5-complete-report.md`.

## Decision

Option A accepted: the text gate is "strong-edge gradient >= off", not ">= ground truth".
No pre-scale sharpening is added. Task 5 wires the validated classic branch with four guards:
HDR hard bypass, source-frame cadence, non-oscillating degradation, and Off/Classic UI only.

## Changes

- `Sources/FramePlanning/RestorationMode.swift`
  - `shaderValue`: 0 off, 1 classic, 2 legacyClear; `neural` resolves 0.
  - `displayCases`: `[.off, .classic]`; Neural is hidden.
  - `effective(_:isTenBit:budgetLocked:)`: Classic only for SDR, requested Classic, unlocked budget.
- `Sources/FramePlanning/RestorationBudgetPolicy.swift` (new)
  - Counts consecutive whole-`preRender` frames over 16.7 ms; locks after 3.
  - Never auto-recovers; only `reset()` re-enables.
- `Sources/PS5Stream/Renderer.swift`
  - `preRender` resolves `effectiveRestoration`, captures the budget epoch, and sends
    `cleanup=0`, `restorationMode=1`, `restorationStrength=1` only when Classic is active.
  - Completion observes total command-buffer GPU time; a budget lock is printed once.
  - `setRestorationMode` and `resetRestorationBudget` reset the policy and increment the epoch.
  - `displayLinkTick` still only presents; `preRender` remains the only restoration caller.
- `Sources/PS5Stream/main.swift`
  - Resets the budget at stream start, busy retry, and HDR reconnect.
- `Sources/PS5Stream/SettingsPanel.swift`
  - Removed the disabled Neural item; the menu is built from `displayCases`.
  - Tracks `NSMenu` begin/end; skips popup mutation while tracking and normalizes exactly one
    checkmark; fixes stale/duplicate dropdown checks.
- `Sources/RenderShaders/ClearShaderSource.swift`
  - Classic composes the luma bilateral with a grainless wide-tap `debandRGB`; legacy retains grain.
  - `strength=0` skips the deband, preserving the zero-residual contract.

## Grainless deband comparison (2026-12-03)

The comparison keeps the 3×3 bilateral and adds the existing wide-tap deband with its final
`grain` term disabled. `debandRGB` now takes the RGB to keep at edges and a grain flag; Classic
passes its bilateral result and `false`, legacy passes the base sample and `true`.

The earlier scene-specific plateau/gradient/high-pass table was produced by an ad-hoc script that
was not retained; those numbers are withdrawn. The retained, reproducible comparison is:

| Metric | Off | Classic (bilateral only) | Classic + grainless deband |
|---|---|---|---|
| HEVC frame 0 PSNR vs GT | 29.6976 | 29.5636 | 29.7263 |
| HEVC frame 0 SSIM vs GT | 0.968604 | 0.945553 | 0.970293 |

`measure-quality.py` reproduces these from the saved PNGs. The earlier `29.7113/0.970634`
bilateral-only value came from a superseded fixture directory. HEVC 6-frame deband remains
29.7175–29.8241 / 0.9703–0.9765. Strong-edge preservation is backed by the Task 4 report
(`top 1%`: GT 247.7847, Off and Classic 188.4470), not by the withdrawn scene table.

GPU deltas: scene 3 `+0.608 ms`, scene 1 `+0.724 ms`, scene 2 `+0.600 ms`, scene 4 `+0.134 ms`;
HEVC 6-frame median `+0.487 ms`; all below 1.5 ms. `strength=0` measured `0 ULP / 0.000 LSB` on
scene 1 and scene 3. Included in Classic. The residual visible banding judgment belongs to Gate A.

Evidence crops: `.omp/research/20261202-1445-1080p-restore/task4/deband-evidence/`.

## Verification

| Check | Result |
|---|---|
| `swift build` | pass |
| `RestorationModeTests` | 12 pass |
| `RestorationBudgetPolicyTests` | 6 pass |
| `ShaderCompileTests` | 1 pass |
| `ClearChromaRegressionTests` | 2 pass |
| `OutputResolutionTests` | 5 pass |
| Focused total | 26 pass |
| Full suite | 120 XCTest + 17 Swift Testing pass |
| `git diff --check` | clean |
| Scene 1/3 deband probe | pass: 0 ULP at strength 0; deltas < 0.73 ms; text edges equal off |
| Reproducible HEVC comparison | pass: frame 0 PSNR/SSIM above Off; 6-frame above Off |
| Ad-hoc scene plateau/gradient metrics | withdrawn: script not retained and numbers not reproducible |
| Scene 4 20-frame `mad` median | pass: 0.209 vs classic 0.195 (offline probe JSON) |
| Settings popup checkmarks | manual: menu begin/end observed; Off/Classic checks stay singular |

The guarded behavior is compile/test verified, and Gate A below records the real-console result.
HDR bypass and 60 Hz execution also follow from the code paths (`RestorationMode.effective` and
the only `preRender` call site).


## Gate A user result (2026-12-03)

Scope: 1080p60 SDR source, Native output, VSync 60. HDR, 1440p/4K, and 120 Hz frame generation
were explicitly out of scope.

| Item | Result |
|---|---|
| HUD/menu text and thin lines | Readable, not "very crisp"; no green or white fringe reported. Subjective softness remains. |
| Dark-gradient banding | Pass: Classic resolves the banding seen with Off. |
| Flicker / ghosting / heavy texture smoothing | Pass: none observed. |
| GPU latency | Pass: under 1 ms. |
| Frame rate | Causal check pass: 55–60 shown also occurs with VSync + Off; `in` drops to 58 before rendering. |

Telemetry (`/tmp/ps5stream-current.log`, 12:33:15–12:39:12):

- Low latency + Classic: 58–59 fps rows have `in` median 58, `pacer_hold` median 19, GPU 0.93 ms,
  RX 40.8 Mbit/s; ≥60 rows have `in` 60, pacer 0, GPU 0.95 ms, RX 9.2 Mbit/s.
- VSync + Off: 58–59 rows have `in` median 58, `no_pend` median 4, GPU 0.35 ms, RX 35.7 Mbit/s;
  ≥60 rows have `in` 60, no_pend 0, GPU 0.39 ms, RX 3.1 Mbit/s.
- `throttle` ≈59–60 in VSync is the 120 Hz display-link beat gate, not a drop. Low latency holds
  burst frames via the pacer instead, with `throttle=0`.
- Classic adds ≈0.5–0.6 ms GPU vs Off but stays far below 16.7 ms. The 57–58 dips track network
  arrival bitrate, not restoration mode. No renderer fix is warranted.

## Review disposition (2026-12-03)

- Fixed: shader `strength` no longer attenuates twice; deband is mixed once with `strength`, and
  `strength=0` skips the whole branch. New `ClearChromaRegressionTests` case failed before the fix
  (2-code jump at strength 0.001) and passes after.
- Fixed: README `V` row restored; `Renderer.swift` still binds `V` and `main.swift` documents it.
- Verified and withdrawn: the ad-hoc scene metrics in the earlier deband table were not
  reproducible from saved PNGs. HEVC PSNR/SSIM were recomputed with `measure-quality.py`.
- Deferred, non-blocking: `FrameDump.notePacketStats` single-slot pairing and async
  `CVPixelBuffer` capture are diagnostic-only Gate 0 paths; they do not touch live playback.
- Deferred, non-blocking: probe `legacyClear` sends mode 0 plus `cleanup=1`, silent invalid CLI
  values, signed-zero ULP comparison, and budget-lock UI indication. None block Phase A sealing.


## Open items

- Gate A on the real console: 1080p60 SDR source, classic vs off. HDR, output resolution, and
  120 Hz frame generation are later rework and are not part of this gate.
- The grainless deband is included; residual 8-bit banding remains a Gate A visual check. If it is
  still objectionable, the fallback is output-level ordered dithering after scaling and RCAS.
- No commit or push in this round.

## Repro

```sh
swift build
swift test --filter 'Restoration|ShaderCompile|ClearChroma|OutputResolution'
.build/debug/EnhancementProbe --input .omp/research/20261202-1445-1080p-restore/task4/gate0-scene3 \
  --output /tmp/deband-scene3 --scale 1 --restore classic --restore-strength 1 --repeat 3 \
  --limit 1 --stride 1 --png-every 1
```

The Task 4 probe commands and fixtures remain in `.omp/report/2026-12-02/restoration-a/task4-probe.md`.
