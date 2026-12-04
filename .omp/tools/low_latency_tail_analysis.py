#!/usr/bin/env python3
"""Offline root-cause scan for a Phase 0 low-latency JSONL trace.

Finds presentedTime fallbacks, prints a +/-20 record window around steady fallbacks, and
attributes decoded→presented p95 to upstream or presentation stages.
"""
import json
import math
import statistics
import sys
from pathlib import Path

FIELDS = (
    "receivedAt", "decodedAt", "enqueuedAt", "preRenderDequeuedAt", "drawableRequestedAt",
    "drawableAt", "gpuStart", "gpuEnd", "committedAt", "presentTakenAt", "presentedAt",
    "targetAt",
)


def pct(values, q):
    if not values:
        return float("nan")
    ordered = sorted(values)
    rank = min(len(ordered) - 1, max(0, math.ceil(len(ordered) * q) - 1))
    return ordered[rank]


def delta(row, start, end):
    a, b = row.get(start, 0), row.get(end, 0)
    if not a or not b:
        return float("nan")
    return max(0.0, (b - a) * 1000)


def line(row):
    if not all(row.get(k) for k in FIELDS):
        return "incomplete record"
    return (
        f"token={row['token']} "
        f"recv→dec={delta(row, 'receivedAt', 'decodedAt'):6.2f} "
        f"dec→pre={delta(row, 'decodedAt', 'preRenderDequeuedAt'):6.2f} "
        f"pre→draw={delta(row, 'preRenderDequeuedAt', 'drawableRequestedAt'):6.2f} "
        f"draw_wait={delta(row, 'drawableRequestedAt', 'drawableAt'):6.2f} "
        f"gpu={delta(row, 'gpuStart', 'gpuEnd'):5.2f} "
        f"gpu→pres={delta(row, 'gpuEnd', 'presentedAt'):6.2f} "
        f"commit→pres={delta(row, 'committedAt', 'presentedAt'):6.2f} "
        f"pres_lead={(row['presentedAt'] - row['targetAt']) * 1000:7.2f} "
        f"valid={row['presentValid']}"
    )


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: low_latency_tail_analysis.py <trace.jsonl>")
    rows = [json.loads(s) for s in Path(sys.argv[1]).read_text().splitlines() if s.strip()]
    if not rows:
        raise SystemExit("empty trace")

    fallbacks = [(i, row) for i, row in enumerate(rows) if not row["presentValid"]]
    steady = [(i, row) for i, row in fallbacks if i >= 10]
    starts = min(r["receivedAt"] for r in rows)
    durations = {
        "receive→decode": [delta(r, "receivedAt", "decodedAt") for r in rows],
        "decoded→presented": [delta(r, "decodedAt", "presentedAt") for r in rows],
        "gpu": [delta(r, "gpuStart", "gpuEnd") for r in rows],
        "gpu→presented": [delta(r, "gpuEnd", "presentedAt") for r in rows],
        "commit→presented": [delta(r, "committedAt", "presentedAt") for r in rows],
    }
    print(f"records={len(rows)} span={max(r['presentedAt'] for r in rows) - starts:.1f}s")
    print(f"fallbacks={len(fallbacks)} steady_fallbacks={len(steady)}")
    for name, values in durations.items():
        print(f"{name:18s} p50={pct(values, .5):7.2f} p95={pct(values, .95):7.2f} "
              f"max={max(values):7.2f}")

    if steady:
        index, row = steady[0]
        lo, hi = max(0, index - 20), min(len(rows), index + 21)
        print(f"\nsteady fallback index={index} token={row['token']} "
              f"t_rel={row['presentedAt'] - starts:.1f}s")
        for i in range(lo, hi):
            recv_gap = "??"
            if i > 0:
                recv_gap = f"{(rows[i]['receivedAt'] - rows[i-1]['receivedAt']) * 1000:6.2f}"
            print(f"[{i:5d}] t={rows[i]['presentedAt'] - starts:7.3f} recv_gap={recv_gap} "
                  f"{line(rows[i])}")

        window = rows[lo:hi]
        for name, values in durations.items():
            subset = [value for row, value in zip(rows, values) if row in window]
            print(f"WINDOW {name:18s} p50={pct(subset, .5):7.2f} "
                  f"p95={pct(subset, .95):7.2f} max={max(subset):7.2f}")

    decoded_p95 = pct(durations["decoded→presented"], .95)
    gpu_present_p95 = pct(durations["gpu→presented"], .95)
    if gpu_present_p95 >= decoded_p95 * 0.75:
        verdict = "presentation/VSync alignment dominates decoded→presented p95"
    else:
        verdict = "upstream receive/decode/queue stages dominate decoded→presented p95"
    print(f"\nverdict: {verdict}")


if __name__ == "__main__":
    main()
