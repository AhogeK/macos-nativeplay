#!/usr/bin/env python3
"""Build Off / Classic+ClampedCAS probe baselines for the pilot validation split."""

import argparse
import json
import shutil
import subprocess
from pathlib import Path

import numpy as np

from probe_luma import probe_luma_paths, load_probe_luma

ROOT = Path(__file__).resolve().parents[3]
DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset"
DEFAULT_PROBE = ROOT / ".build/out/Products/Debug/EnhancementProbe"
WIDTH, HEIGHT = 1920, 1080
CHROMA_BYTES = WIDTH * HEIGHT // 2


def safe_name(value):
    return value.replace("/", "_").replace(" ", "_")


def load_y(path):
    data = np.fromfile(path, dtype=np.uint8)
    if data.size != WIDTH * HEIGHT:
        raise ValueError(f"{path}: {data.size} Y bytes")
    return data.reshape(HEIGHT, WIDTH)


def write_combined_fixture(pairs, key, fixture, frames_per_pair, root):
    fixture.mkdir(parents=True, exist_ok=True)
    paths = []
    starts = {}
    indices = {}
    for pair in pairs:
        starts[pair["id"]] = len(paths)
        choices = np.linspace(0, pair["frames"] - 1,
                              min(frames_per_pair, pair["frames"])).round().astype(int)
        indices[pair["id"]] = choices.tolist()
        paths.extend(root / pair[key][index] for index in choices)
    meta = {
        "width": WIDTH, "height": HEIGHT, "pixelFormat": 875704438,
        "bitsPerComponent": 8, "planes": 2, "bytesPerRowY": WIDTH, "heightY": HEIGHT,
        "bytesPerRowC": WIDTH, "heightC": HEIGHT // 2, "matrix": "ITU_R_709_2",
        "transfer": "ITU_R_709_2", "primaries": "ITU_R_709_2",
        "chromaLocation": "Left", "filePattern": "frame-%03d.bin",
        "frames": len(paths),
    }
    (fixture / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")
    for index, path in enumerate(paths):
        (fixture / f"frame-{index:03d}.bin").write_bytes(
            path.read_bytes() + bytes([128]) * CHROMA_BYTES)
    return starts, indices, len(paths)


def run_probe(probe, fixture, probe_dir, total, restore, cas_strength=None):
    probe_dir.mkdir(parents=True, exist_ok=True)
    command = [
        str(probe), "--input", str(fixture), "--output", str(probe_dir),
        "--scale", "1", "--restore", restore,
        "--limit", str(total), "--stride", "1", "--repeat", "1",
    ]
    if cas_strength is not None:
        command += ["--restore-strength", "1.0", "--cas-strength", str(cas_strength)]
    status = subprocess.run(command, capture_output=True, text=True)
    if status.returncode != 0:
        raise RuntimeError(status.stderr[-2000:])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", default=str(DATASET / "dataset.json"))
    parser.add_argument("--output", default=str(
        ROOT / ".omp/research/restoration/restoration-b/task4-baselines"))
    parser.add_argument("--probe", default=str(DEFAULT_PROBE))
    parser.add_argument("--frames-per-pair", type=int, default=4)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    manifest_path = Path(args.manifest)
    manifest = json.loads(manifest_path.read_text())
    pairs = [pair for pair in manifest["pairs"] if pair["role"] == "validation"]
    output = Path(args.output)
    if args.force and output.exists():
        shutil.rmtree(output)
    output.mkdir(parents=True, exist_ok=True)
    probe = Path(args.probe)
    if not probe.exists():
        raise SystemExit(f"missing probe: {probe}")

    fixture = output / "fixtures" / "combined-degraded"
    gt_fixture = output / "gt-fixtures" / "combined-gt"
    probe_dir = output / "probe" / "combined-degraded"
    gt_probe_dir = output / "gt-probe" / "combined-gt"
    starts, indices, total = write_combined_fixture(
        pairs, "degraded", fixture, args.frames_per_pair, manifest_path.parent)
    gt_starts, gt_indices, gt_total = write_combined_fixture(
        pairs, "gt", gt_fixture, args.frames_per_pair, manifest_path.parent)
    if starts != gt_starts or indices != gt_indices or total != gt_total:
        raise RuntimeError("degraded and GT fixture offsets disagree")
    run_probe(probe, fixture, probe_dir, total, "classicClampedCas", 0.5)
    run_probe(probe, gt_fixture, gt_probe_dir, gt_total, "off")
    all_off, all_cas = probe_luma_paths(probe_dir, total)
    all_gt, _ = probe_luma_paths(gt_probe_dir, gt_total)

    entries = []
    for pair in pairs:
        start = starts[pair["id"]]
        frame_indices = indices[pair["id"]]
        end = start + len(frame_indices)
        off_png, cas_png, gt_png = all_off[start:end], all_cas[start:end], all_gt[start:end]
        first = frame_indices[0]
        y0 = load_y(manifest_path.parent / pair["degraded"][first]).astype(np.float32)
        normalized = (y0 - 16.0) / 219.0
        error = float(np.mean(np.abs(load_probe_luma(off_png[0]) - normalized)))
        clean = load_y(manifest_path.parent / pair["gt"][first]).astype(np.float32)
        gt_error = float(np.mean(np.abs(load_probe_luma(gt_png[0]) - (clean - 16.0) / 219.0)))
        if max(error, gt_error) > 0.01:
            raise RuntimeError(f"{pair['id']}: probe range mismatch "
                               f"off={error:.5f} gt={gt_error:.5f}")
        entries.append({
            "id": pair["id"], "scene": pair["scene"], "qp": pair["qp"],
            "frames": len(frame_indices), "frameIndices": frame_indices,
            "startFrame": start,
            "probeDir": str(probe_dir), "gtProbeDir": str(gt_probe_dir),
            "offPng": [str(path) for path in off_png],
            "casPng": [str(path) for path in cas_png],
            "gtPng": [str(path) for path in gt_png],
            "offLumaMeanAbsError": error, "gtLumaMeanAbsError": gt_error,
            "textRoi": pair.get("text_roi"),
        })
        print(f"{pair['id']}: probe OK, off {error:.5f}, gt {gt_error:.5f}")

    (output / "baselines.json").write_text(json.dumps({
        "manifest": str(args.manifest),
        "probe": str(probe),
        "entries": entries,
    }, indent=2) + "\n")
    print(f"wrote {output / 'baselines.json'}")


if __name__ == "__main__":
    main()
