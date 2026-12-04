#!/usr/bin/env python3
"""Offline heavy 1x probe on real PS5 heldout frames.

Converts 420v limited-range BT.709 planes to full-range RGB [0, 1], runs
spandrel 1x models, and writes 1:1 strips plus 60 fps comparison videos.
"""

import argparse
import json
import sys
from pathlib import Path

import cv2
import numpy as np
import torch
from spandrel import ImageModelDescriptor, ModelLoader

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / ".omp/tools/restoration-b"))
from probe_luma import load_probe_luma  # noqa: E402

WIDTH, HEIGHT = 1920, 1080
Y_BYTES = WIDTH * HEIGHT
C_BYTES = WIDTH * HEIGHT // 2
ROI = (40, 60, 900, 300)
SCENES = ["scene1-hud", "scene2-saturated-ui", "scene3-dark", "scene4-motion"]
VIDEO_SCENES = {"scene1-hud", "scene4-motion"}


def load_planes(path: Path):
    data = path.read_bytes()
    if len(data) != Y_BYTES + C_BYTES:
        raise ValueError(f"{path}: unexpected size {len(data)}")
    y = np.frombuffer(data[:Y_BYTES], dtype=np.uint8).reshape(HEIGHT, WIDTH)
    cbcr = np.frombuffer(data[Y_BYTES:], dtype=np.uint8).reshape(HEIGHT // 2, WIDTH // 2, 2)
    # kCVImageBufferChromaLocation_Left: chroma sample j is horizontally co-sited
    # with luma 2j; vertically centred means luma rows 2j/2j+1 sample at j-0.25/+0.25.
    # warpAffine uses the inverse map, so +0.5 destination offset yields -0.25 source row.
    matrix = np.array([[2.0, 0.0, 0.0], [0.0, 2.0, 0.5]], dtype=np.float32)
    cb = cv2.warpAffine(cbcr[..., 0], matrix, (WIDTH, HEIGHT), flags=cv2.INTER_LINEAR,
                        borderMode=cv2.BORDER_REPLICATE)
    cr = cv2.warpAffine(cbcr[..., 1], matrix, (WIDTH, HEIGHT), flags=cv2.INTER_LINEAR,
                        borderMode=cv2.BORDER_REPLICATE)
    return y, cb, cr


def limited_bt709_to_rgb(y: np.ndarray, cb: np.ndarray, cr: np.ndarray) -> np.ndarray:
    yf = y.astype(np.float32) - 16.0
    cbf = cb.astype(np.float32) - 128.0
    crf = cr.astype(np.float32) - 128.0
    r = 1.164383 * yf + 1.792741 * crf
    g = 1.164383 * yf - 0.213249 * cbf - 0.532909 * crf
    b = 1.164383 * yf + 2.112402 * cbf
    return np.clip(np.stack((r, g, b), axis=-1), 0.0, 255.0).astype(np.uint8)


def normalized_luma_to_limited_code(luma: np.ndarray) -> np.ndarray:
    return np.clip(luma * 219.0 + 16.0, 0, 255).astype(np.uint8)


def load_frames(dataset_root: Path, scene: str):
    clip_dir = dataset_root / "heldout" / scene
    rows = [json.loads(line) for line in (clip_dir / "index.jsonl").read_text().splitlines() if line.strip()]
    cache = ROOT / ".omp/research/20261203-restoration-b/task4-heldout-probe-cache" / scene
    frames = []
    for index, row in enumerate(rows):
        y, cb, cr = load_planes(ROOT / row["frame"])
        off_rgb = limited_bt709_to_rgb(y, cb, cr)
        cas_png = cache / f"frame-{index:03d}-classic-clamped-cas-c0.50.png"
        cas_luma = load_probe_luma(cas_png)
        cas_rgb = limited_bt709_to_rgb(normalized_luma_to_limited_code(cas_luma), cb, cr)
        frames.append((off_rgb, cas_rgb))
    return frames


class ProbeModel:
    def __init__(self, weight: Path, device: torch.device):
        self.descriptor = ModelLoader(device=device).load_from_file(str(weight))
        if not isinstance(self.descriptor, ImageModelDescriptor):
            raise RuntimeError(f"{weight}: not an image model")
        if self.descriptor.scale != 1:
            raise RuntimeError(f"{weight}: scale={self.descriptor.scale}, expected 1")
        self.model = self.descriptor.model.eval()
        self.device = device
        self.name = weight.stem

    @torch.inference_mode()
    def infer(self, rgb_u8: np.ndarray) -> np.ndarray:
        x = torch.from_numpy(rgb_u8.astype(np.float32) / 255.0).permute(2, 0, 1).unsqueeze(0).to(self.device)
        y = self.model(x)
        if isinstance(y, (tuple, list)):
            y = y[0]
        y = y.clamp(0.0, 1.0).float().cpu().permute(0, 2, 3, 1)[0].numpy()
        return np.clip(y * 255.0, 0, 255).astype(np.uint8)


def label_panel(image: np.ndarray, label: str) -> np.ndarray:
    panel = image.copy()
    cv2.rectangle(panel, (0, 0), (320, 34), (0, 0, 0), -1)
    cv2.putText(panel, label, (8, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.65, (255, 255, 255), 2, cv2.LINE_AA)
    return panel


def write_strip(off, cas, probes, path):
    x, y, w, h = ROI
    panels = [off[y:y + h, x:x + w], cas[y:y + h, x:x + w]]
    labels = ["Off", "Classic+CAS"]
    for name, image in probes.items():
        panels.append(image[y:y + h, x:x + w])
        labels.append(name)
    strips = [label_panel(panel, label) for panel, label in zip(panels, labels)]
    cv2.imwrite(str(path), cv2.cvtColor(np.hstack(strips), cv2.COLOR_RGB2BGR))


def write_video(frames, probes_by_frame, path):
    count = len(frames)
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"), 60.0, (3840, 540))
    if not writer.isOpened():
        raise RuntimeError(f"cannot open video writer: {path}")
    for index, (off, cas) in enumerate(frames):
        panels = [off, cas] + [probes_by_frame[index][name] for name in probes_by_frame[index]]
        panels = [cv2.resize(panel, (960, 540), interpolation=cv2.INTER_AREA) for panel in panels]
        strips = [label_panel(panel, label) for panel, label in
                  zip(panels, ["Off", "Classic+CAS"] + list(probes_by_frame[index].keys()))]
        writer.write(cv2.cvtColor(np.hstack(strips), cv2.COLOR_RGB2BGR))
    writer.release()
    return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dataset", default=str(ROOT / ".omp/research/20261203-restoration-b/dataset"))
    parser.add_argument("--output", default=str(ROOT / ".omp/research/20261204-1322-ai-perceptual-enhancement/step1-heavy-probe"))
    parser.add_argument("--weights", nargs="+", required=True, help="name=path")
    parser.add_argument("--scenes", nargs="+", default=SCENES)
    parser.add_argument("--device", default="mps")
    parser.add_argument("--limit", type=int, default=30)
    args = parser.parse_args()

    dataset_root = Path(args.dataset).resolve()
    output = Path(args.output).resolve()
    (output / "crops").mkdir(parents=True, exist_ok=True)
    (output / "videos").mkdir(parents=True, exist_ok=True)

    device = torch.device(args.device if args.device != "auto" else
                          ("mps" if torch.backends.mps.is_available() else "cpu"))
    models = {}
    for spec in args.weights:
        name, path = spec.split("=", 1)
        models[name] = ProbeModel(Path(path).resolve(), device)

    report = {"dataset": str(dataset_root), "device": str(device), "models": {}, "scenes": {}}
    for name, model in models.items():
        report["models"][name] = {
            "weight": str(model.name),
            "architecture": str(model.descriptor.architecture),
            "scale": int(model.descriptor.scale),
        }

    for scene in args.scenes:
        frames = load_frames(dataset_root, scene)[:args.limit]
        if not frames:
            raise RuntimeError(f"{scene}: no frames")
        crop_index = min(15, len(frames) - 1)
        indices = list(range(len(frames))) if scene in VIDEO_SCENES else [crop_index]
        probe_frames = {index: {} for index in indices}
        for name, model in models.items():
            for index in indices:
                probe_frames[index][name] = model.infer(frames[index][0])

        crop_name = f"{scene}-frame{crop_index:03d}-off-cas-probes.png"
        write_strip(frames[crop_index][0], frames[crop_index][1],
                    probe_frames[crop_index], output / "crops" / crop_name)
        report["scenes"][scene] = {"frames": len(frames), "cropIndex": crop_index,
                                   "probedFrames": indices,
                                   "crop": str(output / "crops" / crop_name)}
        if scene in VIDEO_SCENES:
            video_name = f"{scene}-off-cas-probes.mp4"
            write_video(frames, probe_frames, output / "videos" / video_name)
            report["scenes"][scene]["video"] = str(output / "videos" / video_name)
        print(f"done {scene} ({len(indices)} frames x {len(models)} models)", flush=True)

    (output / "probe-metadata.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
