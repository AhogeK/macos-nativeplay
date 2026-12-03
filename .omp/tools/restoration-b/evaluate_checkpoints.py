#!/usr/bin/env python3
"""Evaluate saved Task 4 checkpoints with the shared probe-domain adapter."""

import argparse
import json
from pathlib import Path

import torch

from train import DATASET, ResidualCNN, evaluate, load_pairs

ROOT = Path(__file__).resolve().parents[3]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--weights", nargs="+", required=True)
    parser.add_argument("--baselines", default=str(
        ROOT / ".omp/research/20261203-restoration-b/task4-baselines/baselines.json"))
    parser.add_argument("--output", required=True)
    parser.add_argument("--device", default="auto")
    parser.add_argument("--frames", type=int, default=2)
    args = parser.parse_args()

    manifest = json.loads((DATASET / "dataset.json").read_text())
    pairs = load_pairs(manifest, "validation")
    baselines = json.loads(Path(args.baselines).read_text())
    device = torch.device(args.device if args.device != "auto" else
                          ("mps" if torch.backends.mps.is_available() else "cpu"))
    report = {}
    for path in args.weights:
        checkpoint = torch.load(path, map_location="cpu", weights_only=False)
        model = ResidualCNN(checkpoint["arch"])
        model.load_state_dict(checkpoint["state_dict"])
        model.to(device)
        model.eval()

        result = evaluate(model, pairs, baselines, device, args.frames, False)
        name = Path(path).parent.name
        report[name] = {
            "arch": checkpoint["arch"],
            "loss": checkpoint["loss"],
            "overall": result["overall"],
            "qp22": result["qp22"],
            "qp34Plus": result["qp34Plus"],
        }
        print(f"{name}: probe model PSNR {result['overall']['psnrModelProbe']:.4f} "
              f"vs Off {result['overall']['psnrOffProbe']:.4f} "
              f"vs CAS {result['overall']['psnrCasProbe']:.4f}", flush=True)

    Path(args.output).write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
