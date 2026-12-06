#!/usr/bin/env python3
"""Gate 2 selection over trained runs and heldout reports."""

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
DEFAULT_RUNS = ROOT / ".omp/research/restoration/restoration-b/task4-training-v2/runs"
MIN_EDGE_RATIO = 1.01
MIN_VAL_GAIN = 0.001
MIN_BEST_EPOCH = 3



def validation_gain(summary):
    """Gain of the shipped checkpoint, not the last possibly-regressed epoch."""
    history = [float(row["valPsnrNorm"]) for row in summary.get("history", [])]
    if not history:
        return 0.0
    baseline = history[0]
    best = summary.get("bestValPsnrNorm")
    if best is not None:
        return float(best) - baseline
    return history[-1] - baseline if len(history) >= 2 else 0.0


def candidate_passed(summary, heldout):
    """Return true only when convergence, hard gates, and edge gain all pass."""
    gain = validation_gain(summary)
    edge_ratios = [float(row["edgeModelVsOff"]) for row in heldout.get("clips", {}).values()]
    return (
        int(summary.get("bestEpoch", -1)) >= MIN_BEST_EPOCH
        and gain >= MIN_VAL_GAIN
        and bool(heldout.get("gates", {}).get("all", False))
        and bool(edge_ratios)
        and min(edge_ratios) >= MIN_EDGE_RATIO
    )



def load_json(path):
    return json.loads(path.read_text())


def build_report(runs_dir):
    rows = []
    for run_dir in sorted(Path(runs_dir).glob("*")):
        summary_path = run_dir / "summary.json"
        metrics_path = run_dir / "metrics.json"
        heldout_path = run_dir / "heldout.json"
        if not summary_path.exists() or not heldout_path.exists():
            continue
        summary = load_json(summary_path)
        metrics = load_json(metrics_path) if metrics_path.exists() else summary
        heldout = load_json(heldout_path)
        gate_summary = {**summary, "history": metrics.get("history", summary.get("history", []))}
        history = [float(row["valPsnrNorm"]) for row in gate_summary["history"]]
        config = metrics.get("config", summary.get("config", {}))
        edge_ratios = [float(row["edgeModelVsOff"]) for row in heldout.get("clips", {}).values()]
        weights_ref = heldout.get("weights")
        provenance_ok = bool(weights_ref) and (
            Path(weights_ref).resolve() == (run_dir / "weights.pt").resolve()) and (
            heldout.get("checkpointArch") == config.get("arch"))
        rows.append({
            "name": run_dir.name,
            "arch": summary.get("arch", config.get("arch")),
            "loss": summary.get("loss", config.get("loss")),
            "gradientWeight": config.get("gradient_weight"),
            "bestEpoch": summary.get("bestEpoch"),
            "valGain": validation_gain(gate_summary),
            "minEdgeVsOff": min(edge_ratios) if edge_ratios else 0.0,
            "heldoutGates": heldout.get("gates", {}),
            "provenanceOk": provenance_ok,
            "passed": provenance_ok and candidate_passed(gate_summary, heldout),
        })
    return {
        "runsDir": str(runs_dir),
        "rows": rows,
        "candidates": [row["name"] for row in rows if row["passed"]],
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", default=str(DEFAULT_RUNS))
    parser.add_argument("--output", default=str(DEFAULT_RUNS.parent / "gate2.json"))
    args = parser.parse_args()
    report = build_report(args.runs)
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
