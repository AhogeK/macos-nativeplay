#!/usr/bin/env python3
"""Gate 1 checker for layered upstream softening in the Phase B pilot dataset."""

import argparse
import json
from pathlib import Path

import numpy as np

from metrics import ROI, limited_luma, top1_gradient_2d
from probe_luma import load_probe_luma

ROOT = Path(__file__).resolve().parents[3]
DEFAULT_DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset-softened"
DEFAULT_BASELINES = ROOT / ".omp/research/restoration/restoration-b/task4-baselines-softened"
BAND_ORDER = ("light", "medium", "heavy", "severe")
MIN_DROP = 0.15
MAX_DROP = 0.25


def gate_passed(report):
    """Return true only for range, monotonic band order, and CAS-between-off-and-GT."""
    means = report["bandDrops"]
    drops = [means[name] for name in BAND_ORDER]
    baseline = report["baselineEdge"]
    return (
        MIN_DROP <= report["meanDrop"] <= MAX_DROP
        and all(left <= right for left, right in zip(drops, drops[1:]))
        and baseline["off"] < baseline["cas"] < baseline["gt"]
    )


def read_y(path):
    return np.fromfile(path, dtype=np.uint8).reshape(1080, 1920)


def pair_drop(root, pair, frames):
    roi = tuple(pair.get("text_roi") or ROI)
    clean = []
    degraded = []
    for index in range(min(frames, len(pair["gt"]))):
        gt = limited_luma(read_y(root / pair["gt"][index]))
        candidate = limited_luma(read_y(root / pair["degraded"][index]))
        clean.append(top1_gradient_2d(gt, roi))
        degraded.append(top1_gradient_2d(candidate, roi))
    clean_mean = float(np.mean(clean))
    degraded_mean = float(np.mean(degraded))
    return {
        "gtGradient": clean_mean,
        "degradedGradient": degraded_mean,
        "drop": float(1.0 - degraded_mean / clean_mean) if clean_mean else 0.0,
    }


def edge_mean(paths, roi):
    return float(np.mean([top1_gradient_2d(load_probe_luma(path), roi) for path in paths]))


def baseline_edges(baselines):
    samples = {"off": [], "cas": [], "gt": []}
    for entry in baselines["entries"]:
        roi = tuple(entry.get("textRoi") or ROI)
        samples["off"].append(edge_mean(entry["offPng"], roi))
        samples["cas"].append(edge_mean(entry["casPng"], roi))
        samples["gt"].append(edge_mean(entry["gtPng"], roi))
    return {key: float(np.mean(values)) for key, values in samples.items()}


def build_report(manifest_path, baselines_path, role, frames):
    manifest = json.loads(manifest_path.read_text())
    baselines = json.loads(baselines_path.read_text())
    root = manifest_path.parent
    by_band = {name: [] for name in BAND_ORDER}
    rows = []
    for pair in manifest["pairs"]:
        if pair["role"] != role:
            continue
        name = next(name for name in BAND_ORDER if name in pair["id"])
        result = pair_drop(root, pair, frames)
        by_band[name].append(result["drop"])
        rows.append({"id": pair["id"], "qp": pair["qp"], **result})
    band_drops = {name: float(np.mean(values)) for name, values in by_band.items()}
    report = {
        "manifest": str(manifest_path),
        "baselines": str(baselines_path),
        "role": role,
        "framesPerPair": frames,
        "pairs": len(rows),
        "bandDrops": band_drops,
        "meanDrop": float(np.mean([row["drop"] for row in rows])),
        "baselineEdge": baseline_edges(baselines),
        "rows": rows,
    }
    report["passed"] = gate_passed(report)
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", default=str(DEFAULT_DATASET / "dataset.json"))
    parser.add_argument("--baselines", default=str(DEFAULT_BASELINES / "baselines.json"))
    parser.add_argument("--output", default=str(DEFAULT_DATASET.parent / "gate1.json"))
    parser.add_argument("--role", default="validation")
    parser.add_argument("--frames", type=int, default=4)
    args = parser.parse_args()

    report = build_report(Path(args.manifest), Path(args.baselines), args.role, args.frames)
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n")
    summary = {key: report[key] for key in ("pairs", "bandDrops", "meanDrop",
                                            "baselineEdge", "passed")}
    print(json.dumps(summary, indent=2))
    raise SystemExit(0 if report["passed"] else 1)


if __name__ == "__main__":
    main()
