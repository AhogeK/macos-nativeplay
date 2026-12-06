#!/usr/bin/env python3
"""Contract test for route2-flow-warp-compute.swift."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / ".omp/tools/route2-flow-warp-compute.swift"
FIXTURES = ROOT / ".omp/research/restoration/restoration-b/task4-heldout/fixtures/scene4-motion"

if not SOURCE.exists():
    raise SystemExit(f"missing {SOURCE}")
if not (FIXTURES / "frame-000.bin").exists():
    raise SystemExit(f"missing fixtures in {FIXTURES}")

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "route2-flow-warp-compute"
    compiled = subprocess.run([
        "swiftc", "-O", "-target", "arm64-apple-macosx27.0",
        "-o", str(binary), str(SOURCE),
    ], text=True, capture_output=True)
    if compiled.returncode:
        raise SystemExit(f"compile failed\n{compiled.stdout}\n{compiled.stderr}")

    run = subprocess.run([
        str(binary), "--fixtures", str(FIXTURES),
        "--width", "480", "--height", "270", "--quality", "normal",
        "--warmup", "2", "--iterations", "3",
    ], text=True, capture_output=True, timeout=180)
    if run.returncode:
        raise SystemExit(f"probe failed\n{run.stdout}\n{run.stderr}")

    data = json.loads(run.stdout)
    required = {
        "width", "height", "quality", "flowWidth", "flowHeight", "warmup", "iterations",
        "errorCount", "sourceAttributes", "flowAttributes", "timingsMs", "p50Ms", "p95Ms",
        "p99Ms", "maxMs",
    }
    missing = sorted(required - set(data))
    if missing:
        raise SystemExit(f"missing JSON fields: {missing}")
    if (data["width"], data["height"]) != (480, 270):
        raise SystemExit("wrong source dimensions")
    if data["quality"] != "normal":
        raise SystemExit("wrong quality label")
    if data["warmup"] != 2 or data["iterations"] != 3:
        raise SystemExit("wrong warmup/iteration count")
    if data["errorCount"] != 0:
        raise SystemExit("processing errors reported")
    if len(data["timingsMs"]) != 3:
        raise SystemExit("wrong timing sample count")
    if any(not isinstance(v, (int, float)) or v <= 0 for v in data["timingsMs"]):
        raise SystemExit("non-positive timing sample")
    if not (0 < data["p50Ms"] <= data["p95Ms"] <= data["p99Ms"] <= data["maxMs"]):
        raise SystemExit("bad percentile ordering")
    if data["sourceAttributes"].get("PixelFormatType") != 1380411457:
        raise SystemExit("optical flow source is not RGhA")
    if data["flowAttributes"].get("PixelFormatType") != 843264104:
        raise SystemExit("optical flow output is not 2C0h")

print("route2-flow-warp-compute contract: PASS")
