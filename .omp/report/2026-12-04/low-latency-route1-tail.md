# Route 1 Low-latency tail diagnosis

Date: 2026-12-04 · Trace: `/tmp/ps5stream-phase0-2026-12-04T10-09-19Z-54614.jsonl`

## Offline method

`.omp/tools/low_latency_tail_analysis.py` scans the existing JSONL. It finds `presentValid == false`
records, prints a ±20 record window around steady fallbacks, and compares stage p50/p95 values.
No new console run and no code change were needed.

## Results

- 5188 records, 86.7 s, SDR `420v`, Low latency, no FI.
- `receive→decode`: p50 `1.55 ms`, p95 `2.20 ms`, max `51.87 ms`.
- `decoded→presented`: p50 `2.79 ms`, p95 `16.74 ms`, max `39.23 ms`.
- GPU: p50 `0.37 ms`, p95 `0.53 ms`, max `1.60 ms`.
- `GPU→presented`: p50 `1.44 ms`, p95 `15.55 ms`, max `26.60 ms`.
- `commit→presented`: p50 `2.52 ms`, p95 `16.53 ms`, max `28.09 ms`.

Verdict: the `decoded→presented p95` tail is dominated by presentation/VSync alignment, not by
upstream receive, decode, or queue stages. The local rendering path itself remains very fast.

## Steady fallback

One steady fallback occurs at trace-relative `37.7 s`, token 2255. The ±20 frame window shows:

- receive gaps remain regular (`13–20 ms` alternating pattern).
- `receive→decode` stays around `1–2.4 ms`.
- GPU stays around `0.24–0.52 ms`.
- the fallback frame jumps to `GPU→presented 23.49 ms`, `commit→presented 24.68 ms`, and
  `pres_lead 24.65 ms`.
- adjacent frames 2267 and 2268 also show `12.26 ms` and `18.57 ms` presentation delay, then
  return to normal.

This is a presentation timestamp/VSync-alignment event, not network jitter, decode failure, or GPU
shader cost. It should be investigated at the `CAMetalLayer` / `presentedTime` boundary in a later
60 Hz tail-latency task, not by changing FI scheduling.

Startup has three additional fallbacks in the first few frames and is excluded as warmup noise.
