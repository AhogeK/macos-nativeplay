#!/usr/bin/env python3
"""Contract test for the high-buffer Apple LLFI throughput probe."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / ".omp/tools/vt-llfi-throughput-probe.swift"
FIXTURES = ROOT / ".omp/research/restoration/restoration-b/task4-heldout/fixtures/scene4-motion"

if not SOURCE.exists():
    raise SystemExit(f"missing {SOURCE}")
if not (FIXTURES / "frame-000.bin").exists():
    raise SystemExit(f"missing fixtures in {FIXTURES}")

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "vt-llfi-throughput-probe"
    compiled = subprocess.run([
        "swiftc", "-O", "-target", "arm64-apple-macosx27.0",
        "-o", str(binary), str(SOURCE),
    ], text=True, capture_output=True)
    if compiled.returncode:
        raise SystemExit(f"compile failed\n{compiled.stdout}\n{compiled.stderr}")

    run = subprocess.run([
        str(binary), "--fixtures", str(FIXTURES), "--pipeline", "2",
        "--render-load", "1", "--warmup", "2", "--iterations", "4",
    ], text=True, capture_output=True, timeout=180)
    if run.returncode:
        raise SystemExit(f"probe failed\n{run.stdout}\n{run.stderr}")

    data = json.loads(run.stdout)
    required = {
        "pipeline", "renderLoad", "warmup", "iterations", "errorCount",
        "elapsedWallMs", "throughputMsPerFrame", "outputFps",
        "completionP50Ms", "completionP95Ms", "completionP99Ms",
        "frameP50Ms", "frameP95Ms", "renderP50Ms", "renderP95Ms",
        "renderIntervalP50Ms", "renderIntervalP95Ms",
        "timingsMs", "completionIntervalsMs", "renderTimingsMs", "renderIntervalsMs",
    }
    missing = sorted(required - set(data))
    if missing:
        raise SystemExit(f"missing JSON fields: {missing}")
    if data["pipeline"] != 2 or data["renderLoad"] != 1:
        raise SystemExit("wrong variant labels")
    if data["warmup"] != 2 or data["iterations"] != 4:
        raise SystemExit("wrong warmup/iteration count")
    if data["errorCount"] != 0:
        raise SystemExit("processing errors reported")
    if len(data["timingsMs"]) != 4:
        raise SystemExit("wrong frame timing count")
    if not data["renderTimingsMs"]:
        raise SystemExit("render load did not run")
    if not data["renderIntervalsMs"] or len(data["renderIntervalsMs"]) < 2:
        raise SystemExit("render dispatch cadence was not measured")
    if not (7.0 <= data["renderIntervalP50Ms"] <= 10.0):
        raise SystemExit(f"render interval p50 outside 120 Hz window: {data['renderIntervalP50Ms']}")
    if any(not isinstance(v, (int, float)) or v <= 0 for v in data["timingsMs"]):
        raise SystemExit("non-positive frame timing")
    if not (0 < data["throughputMsPerFrame"] < 1e6):
        raise SystemExit("bad throughput")
    if not (0 < data["completionP50Ms"] <= data["completionP95Ms"] <= data["completionP99Ms"]):
        raise SystemExit("bad completion percentile ordering")

print("vt-llfi-throughput-probe contract: PASS")
