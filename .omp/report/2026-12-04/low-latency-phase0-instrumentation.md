# Phase 0 instrumentation handoff

Date: 2026-12-04 · Build: 96 · Status: instrumentation complete, deterministic baselines collected

## Verified finding from historical logs

The sampled `fi: interpolated 18.66–51.60 ms` lines are **SDR**, not HDR proxy. Every sampled line
says `hdr 0`, and surrounding HUD lines say `native 1080p60 SDR`. The specific 18.66–51.60 ms group
is at 08:23–08:24; the 08:40 stage0 lines are the same SDR mode. Do not pre-blame the HDR proxy path.

## What changed

- `Sources/FramePlanning/Phase0Trace.swift`: testable Phase 0 record, bounded ring, JSONL writer,
  percentile helper, and FI timing/contention model.
- `Sources/PS5Stream/Stage0Trace.swift`: per-frame identity (`token`, real/generated), format,
  queue depths, HID→send, decode inbox wait, VT decode, FI timing/contention/pair enqueue,
  present-valid flag, waterfall timestamps, bounded opt-in JSONL export, and HUD stage summary.
- `Sources/PS5Stream/FrameInterpolator.swift`: carries frame token, source format, produced time,
  FI ms; records FI timing only for pairs actually emitted.
- `Sources/PS5Stream/Renderer.swift`: passes tokens into traces, marks FI timing with real
  pre-render/render/present in-flight counts, tracks render in-flight separately, and reports
  `presentedTime` p10/p50/p95 while excluding fallbacks.
- `Sources/PS5Stream/Input.swift`: carries a timestamp with each controller/fallback event instead
  of sampling a stale static timestamp.
- `Sources/PS5Stream/StreamClient.swift` / `HEVCDecoder.swift`: records inbox wait at actual append
  and VT submit→callback time.
- `Sources/PS5Stream/TempArtifacts.swift`: bounded `/tmp/ps5stream-phase0-*.jsonl` artifact path.

Phase 0 uses software timestamps only. It does not change presentation architecture, frame
selection, queue policy, VSync mode, or the CAS option.

## How to collect a baseline

Run the built app with Phase 0 JSONL enabled:

```bash
PS5STREAM_PHASE0_JSONL=1 \
  /Users/ahogek/ghq/github.com/AhogeK/macos-nativeplay/build/PS5Stream.app/Contents/MacOS/PS5Stream \
  --host <console-ip>
```

Run the executable directly; `open -n` may not carry the environment variable into the GUI app.

The trace path is printed at startup as `stage0: phase0 JSONL /tmp/ps5stream-phase0-*.jsonl`.

Collect separate 60–120 s runs for:

1. Ordinary window, VSync + Frame Generation, SDR.
2. Ordinary window, Low latency (no FG), SDR.
3. Fullscreen, VSync + Frame Generation, SDR.

Record build 96 and window/fullscreen in the run notes. The HUD line now contains
`present gap p10/p50/p95` plus `stage0 hid→send`, `inbox`, `vt`, `fi`, `fi-pair`, and queue stages.

## Live-run defect found and fixed

The first live run connected audio and decoded the first frame but produced no picture and no
JSONL file. A process sample showed the decode queue blocked in `RenderView.enqueue`; the new
code called `lock.lock()` twice on the same non-recursive `NSLock` before its single unlock.
Removed the duplicate lock. The rebuilt binary then presented continuously and wrote
`/tmp/ps5stream-phase0-2026-12-04T09-22-49Z-40865.jsonl` with 5032 records, all `sdr420v`.
This was a smoke test, not a clean baseline: the settings panel and CAS were toggled during it,
and `presentedTime` fallbacks occurred. Do not use it for latency p95 claims.

## Deterministic baselines

Three separate 90 s runs used fixed persisted settings: SDR `420v`, Native, restoration off,
CAS 0. Records and formats:

| Run | Trace | Records | Span | Kinds | Invalid |
| --- | --- | ---: | ---: | --- | ---: |
| Window VSync+FG | `10-07-37Z-53982.jsonl` | 7186 | 86.8 s | 5190 real / 1996 generated | 2 startup |
| Window Low latency | `10-09-19Z-54614.jsonl` | 5188 | 86.7 s | 5188 real | 4 startup/30 s |
| Fullscreen VSync+FG | `10-11-07Z-55270.jsonl` | 6672 | 87.3 s | 5218 real / 1454 generated | 2 startup |

Clean interiors exclude startup fallbacks; Low latency also excludes the single 30 s fallback.

| Run | Clean window | Gap p10/p50/p95 | `8.3 ms` | dec→pre | real dec→pres | GPU | GPU→pres |
| --- | --- | --- | ---: | --- | --- | --- | --- |
| Win FG | 5–85 s, n=6613 | `8.33/8.34/16.67` | 55.5% | `39.66/51.99` | `85.78/100.80` | `0.34/0.54` | `23.46/31.65` |
| Window LL | 40–85 s, n=2677 | `11.83/16.62/25.00` | 10.5% | `0.03/0.04` | `2.84/16.65` | `0.38/0.53` | `1.44/15.48` |
| Full FG | 5–85 s, n=6177 | `8.33/16.66/16.67` | 44.5% | `31.38/42.65` | `65.14/78.35` | `0.29/0.40` | `7.72/15.99` |

Generated-frame `dec→present` p50/p95: window `90.85/107.46 ms`, fullscreen `73.45/83.35 ms`.
Generated share of clean records: window `27.8%`, fullscreen `22.3%`. Real source receive gap
p50/p95: window FG `16.82/20.93 ms`, Low latency `16.90/19.66 ms`, fullscreen FG `16.56/19.81 ms`.

Unique FI tokens in clean windows: window FG `19.70/24.08 ms` p50/p95, max `26.62 ms`,
contended `907/1837`; fullscreen FG `18.91/23.41 ms`, max `49.41 ms`, contended `1310/1376`.
Uncontended window FI is still `19.71/23.22 ms`. Both miss the `< 12 ms` hard line and exceed
the `16.67 ms` source period. Do not rewrite scheduler queues first: investigate VT compute,
source format, and GPU contention.

Fullscreen reduced `GPU→present` p50 from `23.46 ms` to `7.72 ms`, but did not lock 120 Hz:
only `44.5%` of gaps were `8.3 ms` and p50 was `16.66 ms`. Window FG had `55.5%` at `8.3 ms`
and p50 `8.34 ms`, but higher compositor wait. Low latency had the lowest local path
(`dec→present p50 2.84 ms`) and normal 60 Hz cadence.

Strict full-run gate still fails because all three traces contain nonzero startup fallbacks.
Clean interior numbers are diagnostic windows, not full-run gate passes.

## Disproof / validity rules

- Any run with `zero > 0` presentedTime fallbacks is invalid for latency claims.
- Cadence sanity comes first: if present gap p50 is `16.7 ms` in the ordinary window, record
  ProMotion downshift; do not interpret `commit→present` as queue delay until that is resolved.
- If `fi p95 >= 12 ms`, do not proceed to scheduler rewrites. Investigate VT compute, source format,
  and GPU contention first. Target is `fi p95 < 8.33 ms`.
- Generated and real frames must be compared separately by `kind`; do not average them.

## Verification

- Focused `Phase0TraceTests`: 5 passed.
- Full `swift test`: all suites passed.
- `Tools/make-app.sh`: build 96 produced.
- `.omp/tools/check-ai-boundary.sh`: PASS.
- `git diff --check`: PASS.
- Two independent reviewer passes were run. They fixed earlier input lock and paused-frame
  findings but missed the duplicate lock in `enqueue`; the live smoke test exposed it.
- After the fix, rebuild and live run presented continuously and produced the JSONL named above.

No commit was made.
