#!/usr/bin/env python3
"""Run held-out hard gates on a trained Task 4 luma restorer."""

import argparse
import json
import shutil
import subprocess
from pathlib import Path

import cv2
import numpy as np
import torch

from probe_luma import load_probe_luma
from metrics import top1_gradient_2d
from train import local_overshoot, model_from_checkpoint

ROOT = Path(__file__).resolve().parents[3]
DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset"
DEFAULT_PROBE = ROOT / ".build/out/Products/Debug/EnhancementProbe"
DEFAULT_WEIGHTS = (ROOT / ".omp/research/restoration/restoration-b/task4-training/"
                   "runs/base24_l1_gradient/weights.pt")
Y_BYTES = 1920 * 1080
ROI = (40, 60, 900, 300)


def load_manifest(root):
    return json.loads((Path(root) / "dataset.json").read_text())


def heldout_clip_dir(root, clip):
    return Path(root) / "heldout" / clip




def build_model(checkpoint, device):
    return model_from_checkpoint(checkpoint, device)

def normalize(code, pixel_format):
    if pixel_format == 875704438:
        return np.clip((code.astype(np.float32) - 16.0) / 219.0, 0.0, 1.0)
    return code.astype(np.float32) / 255.0


def temporal_mad(frames):
    return float(np.mean([np.mean(np.abs(b - a)) for a, b in zip(frames, frames[1:])]))


def make_fixture(clip_dir, rows, output):
    if output.exists():
        shutil.rmtree(output)
    output.mkdir(parents=True)
    shutil.copy2(clip_dir / "meta.json", output / "meta.json")
    for index, row in enumerate(rows):
        source = ROOT / row["frame"]
        (output / f"frame-{index:03d}.bin").write_bytes(source.read_bytes())


def crop_strip(off, model, cas, path):
    x, y, w, h = ROI
    panels = [off[y:y + h, x:x + w], model[y:y + h, x:x + w], cas[y:y + h, x:x + w]]
    panels = [cv2.cvtColor(panel, cv2.COLOR_GRAY2BGR) for panel in panels]
    label_height = 28
    strip = np.zeros((h + label_height, w * 3 + 16, 3), dtype=np.uint8)
    for index, panel in enumerate(panels):
        left = index * (w + 8)
        strip[label_height:label_height + h, left:left + w] = panel
        cv2.putText(strip, ("Off", "Model", "Classic+CAS")[index],
                    (left + 8, 20), cv2.FONT_HERSHEY_SIMPLEX, 0.6,
                    (255, 255, 255), 1, cv2.LINE_AA)
    cv2.imwrite(str(path), strip)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--weights", default=str(DEFAULT_WEIGHTS))
    parser.add_argument("--dataset", default=str(DATASET))
    parser.add_argument("--probe", default=str(DEFAULT_PROBE))
    parser.add_argument("--output", default=str(
        ROOT / ".omp/research/restoration/restoration-b/task4-heldout"))
    parser.add_argument("--device", default="auto")
    parser.add_argument("--probe-cache", default=None)
    args = parser.parse_args()
    dataset_root = Path(args.dataset).resolve()
    probe_cache = Path(args.probe_cache) if args.probe_cache else None
    checkpoint = torch.load(args.weights, map_location="cpu", weights_only=False)
    device = torch.device(args.device if args.device != "auto" else
                          ("mps" if torch.backends.mps.is_available() else "cpu"))
    model = build_model(checkpoint, device)
    model.eval()
    probe = Path(args.probe)
    if probe_cache is None and not probe.exists():
        raise SystemExit(f"missing probe: {probe}")

    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    manifest = load_manifest(dataset_root)
    clips = [pair for pair in manifest["pairs"] if pair["role"] == "heldout"]
    report = {"weights": args.weights, "checkpointArch": checkpoint["arch"],
              "clips": {}, "roi": ROI}

    for pair in clips:
        clip_dir = heldout_clip_dir(dataset_root, pair["clip"])
        meta = json.loads((clip_dir / "meta.json").read_text())
        if meta["pixelFormat"] != 875704438:
            raise RuntimeError(f"{pair['clip']}: expected 420v metadata, got {meta['pixelFormat']}")
        rows = [json.loads(line) for line in
                (clip_dir / "index.jsonl").read_text().splitlines() if line.strip()]
        probe_dir = (probe_cache / pair["clip"] if probe_cache
                     else output / "probe" / pair["clip"])
        if probe_cache is None:
            fixture = output / "fixtures" / pair["clip"]
            make_fixture(clip_dir, rows, fixture)
            probe_dir.mkdir(parents=True, exist_ok=True)
            status = subprocess.run([
                str(probe), "--input", str(fixture), "--output", str(probe_dir),
                "--scale", "1", "--restore", "classicClampedCas",
                "--restore-strength", "1.0", "--cas-strength", "0.5",
                "--limit", str(len(rows)), "--stride", "1", "--repeat", "1",
            ], capture_output=True, text=True)
            if status.returncode != 0:
                raise RuntimeError(status.stderr[-2000:])
        else:
            for index in range(len(rows)):
                expected = probe_dir / f"frame-{index:03d}-classic-clamped-cas-c0.50.png"
                if not expected.exists():
                    raise RuntimeError(f"missing cached probe PNG: {expected}")

        off_frames, model_frames, cas_frames = [], [], []
        edges, overshoot = [], []
        with torch.no_grad():
            for index, row in enumerate(rows):
                raw = (ROOT / row["frame"]).read_bytes()[:Y_BYTES]
                code = np.frombuffer(raw, dtype=np.uint8).reshape(1080, 1920)
                off = normalize(code, meta["pixelFormat"])
                tensor = torch.from_numpy(np.ascontiguousarray(off)).unsqueeze(0).unsqueeze(0).to(device)
                predicted = model(tensor).squeeze().cpu().numpy().clip(0.0, 1.0).astype(np.float32)
                cas = load_probe_luma(probe_dir / f"frame-{index:03d}-classic-clamped-cas-c0.50.png")
                off_frames.append(off)
                model_frames.append(predicted)
                cas_frames.append(cas)
                edges.append({
                    "off": top1_gradient_2d(off, ROI),
                    "model": top1_gradient_2d(predicted, ROI),
                    "cas": top1_gradient_2d(cas, ROI),
                })
                overshoot.append(local_overshoot(predicted, off, ROI, peak=219.0))
        edge_mean = {key: float(np.mean([row[key] for row in edges])) for key in edges[0]}
        over_fraction = max(row["fractionOver2Codes"] for row in overshoot)
        over_max = max(row["maxCodes"] for row in overshoot)
        clip_result = {
            "frames": len(rows),
            "edge": edge_mean,
            "edgeModelVsOff": edge_mean["model"] / edge_mean["off"],
            "overshootFractionMax": over_fraction,
            "overshootMaxCodes": over_max,
            "temporalMadOff": temporal_mad(off_frames),
            "temporalMadModel": temporal_mad(model_frames),
            "temporalMadCas": temporal_mad(cas_frames),
        }
        clip_result["temporalMadModelVsOff"] = (clip_result["temporalMadModel"] /
                                                clip_result["temporalMadOff"])
        strip = output / "crops" / f"{pair['clip']}-frame015-off-model-cas.png"
        strip.parent.mkdir(parents=True, exist_ok=True)
        scale = 255.0
        crop_strip((off_frames[15] * scale).clip(0, 255).astype(np.uint8),
                   (model_frames[15] * scale).clip(0, 255).astype(np.uint8),
                   (cas_frames[15] * scale).clip(0, 255).astype(np.uint8), strip)
        clip_result["crop"] = str(strip)
        report["clips"][pair["clip"]] = clip_result
        print(f"{pair['clip']}: edge {clip_result['edgeModelVsOff']:.3f} "
              f"over {over_fraction:.5f}/{over_max:.2f} "
              f"mad {clip_result['temporalMadModelVsOff']:.3f}", flush=True)

    edge_ratios = [clip["edgeModelVsOff"] for clip in report["clips"].values()]
    motion = report["clips"]["scene4-motion"]
    report["gates"] = {
        "textEdgeNoSoftening": bool(min(edge_ratios) >= 0.98),
        "textStrokeNoHallucination": bool(max(edge_ratios) <= 1.35),
        "localOvershoot": bool(max(c["overshootFractionMax"] for c in report["clips"].values()) <= 0.005
                               and max(c["overshootMaxCodes"] for c in report["clips"].values()) <= 4.0),
        "scene4Temporal": bool(motion["temporalMadModelVsOff"] <= 1.05),
    }
    report["gates"]["all"] = all(report["gates"].values())
    (output / "heldout.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report["gates"], indent=2), flush=True)


if __name__ == "__main__":
    main()
