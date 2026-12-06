#!/usr/bin/env python3
"""Contract test for route2-visual-strip.py."""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / ".omp/tools/route2-visual-strip.py"
FIXTURES = ROOT / ".omp/research/restoration/restoration-b/task4-heldout/fixtures/scene1-hud"

if not SCRIPT.exists():
    raise SystemExit(f"missing {SCRIPT}")
if not (FIXTURES / "frame-000.bin").exists():
    raise SystemExit(f"missing fixtures in {FIXTURES}")

missing = subprocess.run([sys.executable, str(SCRIPT), "--repeat", "/tmp/no-such-dir",
                          "--warp", "/tmp/no-such-dir", "--out", "/tmp/no-such-out"],
                         text=True, capture_output=True)
if missing.returncode == 0:
    raise SystemExit("missing inputs should fail")

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    repeat, warp, out = root / "repeat", root / "warp", root / "out"
    for directory in (repeat, warp):
        directory.mkdir()
        for i in range(2):
            raw = (FIXTURES / f"frame-{i:03d}.bin").read_bytes()
            (directory / f"frame-{i:03d}-y.bin").write_bytes(raw[:1920 * 1080])
            (directory / f"frame-{i:03d}-c.bin").write_bytes(raw[1920 * 1080:])

    run = subprocess.run([
        sys.executable, str(SCRIPT), "--repeat", str(repeat), "--warp", str(warp),
        "--out", str(out), "--frames", "2",
    ], text=True, capture_output=True, timeout=180)
    if run.returncode:
        raise SystemExit(f"visual helper failed\n{run.stdout}\n{run.stderr}")
    expected = [
        out / "repeat-000.png", out / "warp-000.png",
        out / "strip-000.png", out / "crop-hud-000.png", out / "crop-motion-000.png",
        out / "repeat-apple-warp-120fps.mp4", out / "repeat-apple-warp-halfspeed-60fps.mp4",
    ]
    absent = [str(p) for p in expected if not p.exists()]
    if absent:
        raise SystemExit(f"missing outputs: {absent}")

print("route2-visual-strip contract: PASS")
