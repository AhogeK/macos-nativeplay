#!/usr/bin/env python3
"""Audit pilot dataset PSNR, MAE, frame alignment, and limited-range Y codes."""

import json
import statistics
from pathlib import Path

import numpy as np

from metrics import PSNR_PEAK, mean_abs_error, psnr_db

ROOT = Path(__file__).resolve().parents[3]
DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset"


def load_y(path):
    return np.fromfile(DATASET / path, dtype=np.uint8)


def synthetic_pairs():
    pairs = json.loads((DATASET / "dataset.json").read_text())["pairs"]
    return [pair for pair in pairs if pair["role"] != "heldout"]


def report_bands(pairs):
    for qp in sorted({pair["qp"] for pair in pairs}):
        psnrs = []
        errors = []
        for pair in pairs:
            if pair["qp"] != qp:
                continue
            for reference, candidate in zip(pair["gt"], pair["degraded"]):
                reference = load_y(reference).astype(np.float64)
                candidate = load_y(candidate).astype(np.float64)
                psnrs.append(psnr_db(reference, candidate))
                errors.append(mean_abs_error(reference, candidate))
        print(
            f"qp={qp} frames={len(psnrs)} "
            f"median_psnr={statistics.median(psnrs):.4f} "
            f"min_psnr={min(psnrs):.4f} max_psnr={max(psnrs):.4f} "
            f"median_mae={statistics.median(errors):.4f}"
        )


def report_alignment(pairs):
    for scene in sorted({pair["scene"] for pair in pairs}):
        pair = next(pair for pair in pairs
                    if pair["scene"] == scene and pair["qp"] == 22 and pair["role"] == "train")
        reference = [load_y(path).astype(np.float64) for path in pair["gt"]]
        candidate = [load_y(path).astype(np.float64) for path in pair["degraded"]]
        scores = []
        for offset in range(-2, 3):
            squared = []
            for index, frame in enumerate(reference):
                other = index + offset
                if 0 <= other < len(candidate):
                    squared.append((frame - candidate[other]) ** 2)
            mse = float(np.mean(np.concatenate([values.ravel() for values in squared])))
            scores.append((offset, 20.0 * np.log10(PSNR_PEAK / np.sqrt(mse))))
        print(f"{scene} " + " ".join(f"offset={offset}:{score:.3f}"
                                     for offset, score in scores))


def report_codes(pairs):
    lows = []
    highs = []
    for pair in pairs:
        for path in pair["gt"] + pair["degraded"]:
            frame = load_y(path)
            lows.append(int(frame.min()))
            highs.append(int(frame.max()))
    print(f"y_min={min(lows)} y_max={max(highs)} frames={len(lows)}")


def main():
    pairs = synthetic_pairs()
    report_bands(pairs)
    report_alignment(pairs)
    report_codes(pairs)


if __name__ == "__main__":
    main()
