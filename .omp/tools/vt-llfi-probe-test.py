#!/usr/bin/env python3
"""Contract checks for the isolated VT low-latency frame-interpolation probe."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / ".omp/tools/vt-llfi-probe.swift"
FIXTURES = ROOT / ".omp/research/restoration/restoration-b/task4-heldout/fixtures/scene4-motion"
TARGET = ROOT / ".build/vt-llfi-probe"

if not SOURCE.exists():
    raise SystemExit(f"missing {SOURCE}")
if not (FIXTURES / "frame-000.bin").exists():
    raise SystemExit(f"missing fixtures in {FIXTURES}")

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "vt-llfi-probe"
    compile = subprocess.run([
        "swiftc", "-O", "-target", "arm64-apple-macosx27.0",
        "-o", str(binary), str(SOURCE),
    ], text=True, capture_output=True)
    if compile.returncode:
        raise SystemExit(f"compile failed\n{compile.stdout}\n{compile.stderr}")

    run = subprocess.run([
        str(binary), "--fixtures", str(FIXTURES), "--width", "1280", "--height", "720",
        "--api", "completion", "--source", "resolved", "--warmup", "2", "--iterations", "3",
    ], text=True, capture_output=True, timeout=120)
    if run.returncode:
        raise SystemExit(f"probe failed\n{run.stdout}\n{run.stderr}")

    data = json.loads(run.stdout)
    required = {
        "width", "height", "api", "sourceMode", "warmup", "iterations", "errorCount",
        "sourceAttributes", "destinationAttributes", "sourcePoolAttributes",
        "destinationPoolAttributes", "attachmentsMatch", "timingsMs", "p50Ms", "p95Ms",
        "p99Ms", "maxMs",
    }
    missing = sorted(required - set(data))
    if missing:
        raise SystemExit(f"missing JSON fields: {missing}")
    if data["width"] != 1280 or data["height"] != 720:
        raise SystemExit("wrong output dimensions")
    if data["api"] != "completion" or data["sourceMode"] != "resolved":
        raise SystemExit("wrong variant labels")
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
    source_attrs = data["sourceAttributes"]
    if source_attrs.get("PixelFormatType") != 875704438:
        raise SystemExit("config source is not 420v")
    if "IOSurfaceProperties" not in source_attrs:
        raise SystemExit("config source is not IOSurface-backed")
    destination_attrs = data["destinationAttributes"]
    if destination_attrs.get("PixelFormatType") != 875704438:
        raise SystemExit("config destination is not 420v")
    if "IOSurfaceProperties" not in destination_attrs:
        raise SystemExit("config destination is not IOSurface-backed")

print("vt-llfi-probe contract: PASS")
