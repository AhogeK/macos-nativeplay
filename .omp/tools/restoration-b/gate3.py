#!/usr/bin/env python3
"""Gate 3 contracts for Clamp-First v3 arms."""

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
DEFAULT_RUNS = ROOT / ".omp/research/restoration/restoration-b-v3/runs"
ZERO_TOLERANCE = 0.001
MAX_ENVELOPE_CODES = 4.0
MAX_RINGING_FRAC = 0.005
MAX_RINGING_CODES = 8.0
MAX_DARK_FRAC = 0.0
MAX_OTHER_FRAC = 0.005
MIN_EDGE_RATIO = 1.01
MAX_EDGE_RATIO = 1.35
MAX_TEMPORAL_MAD = 1.05


def candidate_passed(arm):
    """Return true only when ringing, envelope, and heldout contracts all pass."""
    mode = arm.get("clampMode")
    envelope_limit = ZERO_TOLERANCE if mode == "zero" else MAX_ENVELOPE_CODES
    if arm.get("ringingFrac", 1.0) > MAX_RINGING_FRAC:
        return False
    if arm.get("ringingMaxCodes", 1e9) > MAX_RINGING_CODES:
        return False
    if arm.get("envelopeMaxCodes", 1e9) > envelope_limit:
        return False
    clips = arm.get("heldout", {})
    if len(clips) != 4:
        return False
    for name, clip in clips.items():
        limit = MAX_DARK_FRAC if name == "scene3-dark" else MAX_OTHER_FRAC
        if clip.get("overshootFractionMax", 1.0) > limit:
            return False
        if clip.get("overshootMaxCodes", 1e9) > MAX_ENVELOPE_CODES:
            return False
        edge = clip.get("edgeModelVsOff", 0.0)
        if not MIN_EDGE_RATIO <= edge <= MAX_EDGE_RATIO:
            return False
    motion = clips.get("scene4-motion", {})
    if motion.get("temporalMadModelVsOff", 1e9) > MAX_TEMPORAL_MAD:
        return False
    return True


def load_json(path):
    return json.loads(path.read_text())


def build_report(runs_dir):
    rows = []
    for run_dir in sorted(Path(runs_dir).glob("*")):
        metrics_path = run_dir / "metrics.json"
        heldout_path = run_dir / "heldout.json"
        if not metrics_path.exists() or not heldout_path.exists():
            continue
        metrics = load_json(metrics_path)
        heldout = load_json(heldout_path)
        config = metrics.get("config", {})
        rows_data = metrics.get("rows", [])
        arm = {
            "name": run_dir.name,
            "clampMode": config.get("clamp_mode"),
            "ringingFrac": (max(row["ringingFrac"] for row in rows_data)
                            if rows_data else 1.0),
            "ringingMaxCodes": (max(row["ringingMaxCodes"] for row in rows_data)
                                if rows_data else 1e9),
            "envelopeMaxCodes": (max(row["envelopeMaxCodes"] for row in rows_data)
                                 if rows_data else 1e9),
            "heldout": heldout.get("clips", {}),
        }
        arm["passed"] = candidate_passed(arm)
        rows.append(arm)
    return {
        "runsDir": str(runs_dir),
        "rows": rows,
        "candidates": [row["name"] for row in rows if row["passed"]],
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", default=str(DEFAULT_RUNS))
    parser.add_argument("--output", default=str(DEFAULT_RUNS.parent / "gate3.json"))
    args = parser.parse_args()
    report = build_report(args.runs)
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
