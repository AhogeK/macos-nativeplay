#!/usr/bin/env python3
"""Offline motion-compensated temporal luma probe for Native 1080p SDR."""

import argparse
import json
from pathlib import Path

import cv2
import numpy as np

from metrics import top1_gradient_2d
from probe_luma import load_probe_luma

ROOT = Path(__file__).resolve().parents[3]
DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset"
CACHE = ROOT / ".omp/research/restoration/restoration-b/task4-heldout-probe-cache"
OUTPUT = ROOT / ".omp/research/frame-generation/temporal-probe"
CLIPS = ("scene1-hud", "scene2-saturated-ui", "scene3-dark", "scene4-motion")
STRIP_CLIPS = ("scene1-hud", "scene4-motion")
ROI = (40, 60, 900, 300)
MAX_HISTORY = 3
CONFIDENCE_SIGMA = 0.03


def read_luma(path: Path, width: int, height: int, bytes_per_row: int) -> np.ndarray:
    """Read the padded Y plane without including chroma or row padding."""
    payload = Path(path).read_bytes()[:bytes_per_row * height]
    padded = np.frombuffer(payload, dtype=np.uint8).reshape(height, bytes_per_row)
    return np.ascontiguousarray(padded[:, :width])


def normalize_luma(code: np.ndarray) -> np.ndarray:
    return np.clip((code.astype(np.float32) - 16.0) / 219.0, 0.0, 1.0)


def warp_to_current(previous: np.ndarray, flow: np.ndarray) -> np.ndarray:
    """Sample previous luma at current coordinates using previous-to-current flow."""
    height, width = previous.shape
    grid_y, grid_x = np.mgrid[0:height, 0:width].astype(np.float32)
    map_x = grid_x - flow[..., 0]
    map_y = grid_y - flow[..., 1]
    return cv2.remap(previous, map_x, map_y, interpolation=cv2.INTER_LINEAR,
                     borderMode=cv2.BORDER_REPLICATE)


def fusion_confidence(current: np.ndarray, candidate: np.ndarray) -> np.ndarray:
    return np.exp(-np.abs(candidate.astype(np.float32) - current) / CONFIDENCE_SIGMA)


def local_envelope(image: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    padded = np.pad(image, 1, mode="edge")
    lo = padded[:-2, :-2].copy()
    hi = padded[:-2, :-2].copy()
    for dy in (0, 1, 2):
        for dx in (0, 1, 2):
            if dy == 1 and dx == 1:
                continue
            tile = padded[dy:dy + image.shape[0], dx:dx + image.shape[1]]
            lo = np.minimum(lo, tile)
            hi = np.maximum(hi, tile)
    return lo, hi


def temporal_fuse(current: np.ndarray, aligned: list[np.ndarray],
                  strength: float = 1.0) -> np.ndarray:
    numerator = current.astype(np.float32).copy()
    denominator = np.ones_like(numerator)
    for candidate in aligned:
        confidence = fusion_confidence(current, candidate) * float(strength)
        numerator += candidate.astype(np.float32) * confidence
        denominator += confidence
    fused = numerator / denominator
    lo, hi = local_envelope(current)
    return np.clip(fused, lo, hi).astype(np.float32)


def optical_flow(previous: np.ndarray, current: np.ndarray) -> np.ndarray:
    previous_code = np.clip(previous * 219.0 + 16.0, 0, 255).astype(np.uint8)
    current_code = np.clip(current * 219.0 + 16.0, 0, 255).astype(np.uint8)
    return cv2.calcOpticalFlowFarneback(previous_code, current_code, None,
                                        0.5, 3, 15, 3, 5, 1.2, 0)


def overshoot(candidate: np.ndarray, reference: np.ndarray,
              roi: tuple[int, int, int, int]) -> dict:
    kernel = np.ones((3, 3), np.uint8)
    lo = cv2.erode(reference.astype(np.float32), kernel)
    hi = cv2.dilate(reference.astype(np.float32), kernel)
    over = np.maximum(candidate - hi, lo - candidate)
    x, y, w, h = roi
    region = over[y:y + h, x:x + w]
    return {"fractionOver2Codes": float(np.mean(region > 2.0 / 255.0)),
            "maxCodes": float(np.max(region) * 219.0)}


def temporal_mad(frames: list[np.ndarray]) -> float:
    return float(np.mean([np.mean(np.abs(b - a)) for a, b in zip(frames, frames[1:])]))


def crop_strip(off: np.ndarray, temporal: np.ndarray, cas: np.ndarray,
               path: Path) -> None:
    x, y, w, h = ROI
    panels = [off[y:y + h, x:x + w], temporal[y:y + h, x:x + w],
              cas[y:y + h, x:x + w]]
    panels = [(panel * 255.0).clip(0, 255).astype(np.uint8) for panel in panels]
    panels = [cv2.cvtColor(panel, cv2.COLOR_GRAY2BGR) for panel in panels]
    label_height = 28
    strip = np.zeros((h + label_height, w * 3 + 16, 3), dtype=np.uint8)
    for index, panel in enumerate(panels):
        left = index * (w + 8)
        strip[label_height:label_height + h, left:left + w] = panel
        cv2.putText(strip, ("Off", "Temporal", "Classic+CAS")[index],
                    (left + 8, 20), cv2.FONT_HERSHEY_SIMPLEX, 0.6,
                    (255, 255, 255), 1, cv2.LINE_AA)
    path.parent.mkdir(parents=True, exist_ok=True)
    cv2.imwrite(str(path), strip)


def run_clip(clip: str, dataset_root: Path, cache: Path, output: Path,
             make_strip: bool) -> dict:
    clip_dir = dataset_root / "heldout" / clip
    meta = json.loads((clip_dir / "meta.json").read_text())
    rows = [json.loads(line) for line in
            (clip_dir / "index.jsonl").read_text().splitlines() if line.strip()]
    width, height = meta["width"], meta["height"]
    off_frames = [normalize_luma(read_luma(ROOT / row["frame"], width, height,
                                           meta["bytesPerRowY"])) for row in rows]
    temporal_frames = []
    for index, current in enumerate(off_frames):
        aligned = []
        for distance in range(1, min(MAX_HISTORY, index) + 1):
            previous = off_frames[index - distance]
            aligned.append(warp_to_current(previous, optical_flow(previous, current)))
        temporal_frames.append(temporal_fuse(current, aligned))
    cas_frames = [load_probe_luma(cache / clip /
                                  f"frame-{index:03d}-classic-clamped-cas-c0.50.png")
                  for index in range(len(rows))]
    edges = {key: float(np.mean([top1_gradient_2d(frame, ROI) for frame in frames]))
             for key, frames in (("off", off_frames), ("temporal", temporal_frames),
                                 ("cas", cas_frames))}
    overshoots = [overshoot(candidate, reference, ROI)
                  for candidate, reference in zip(temporal_frames, off_frames)]
    mad_off = temporal_mad(off_frames)
    mad_temporal = temporal_mad(temporal_frames)
    result = {
        "frames": len(rows),
        "roi": ROI,
        "edge": edges,
        "edgeTemporalVsOff": edges["temporal"] / edges["off"],
        "edgeTemporalVsCas": edges["temporal"] / edges["cas"],
        "overshootFractionMax": max(row["fractionOver2Codes"] for row in overshoots),
        "overshootMaxCodes": max(row["maxCodes"] for row in overshoots),
        "temporalMadOff": mad_off,
        "temporalMadTemporal": mad_temporal,
        "temporalMadRatio": mad_temporal / mad_off,
    }
    if make_strip:
        frame = min(15, len(off_frames) - 1)
        strip = output / "crops" / f"{clip}-frame{frame:03d}-off-temporal-cas.png"
        crop_strip(off_frames[frame], temporal_frames[frame], cas_frames[frame], strip)
        result["crop"] = str(strip)
    return result


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dataset", default=str(DATASET))
    parser.add_argument("--cache", default=str(CACHE))
    parser.add_argument("--output", default=str(OUTPUT))
    args = parser.parse_args()
    dataset_root, cache, output = Path(args.dataset), Path(args.cache), Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    report = {"clips": {}, "maxHistory": MAX_HISTORY, "confidenceSigma": CONFIDENCE_SIGMA}
    for clip in CLIPS:
        result = run_clip(clip, dataset_root, cache, output, clip in STRIP_CLIPS)
        report["clips"][clip] = result
        print(f"{clip}: edge temporal/off {result['edgeTemporalVsOff']:.3f} "
              f"temporal/cas {result['edgeTemporalVsCas']:.3f} "
              f"over {result['overshootFractionMax']:.5f}/{result['overshootMaxCodes']:.2f} "
              f"mad {result['temporalMadRatio']:.3f}", flush=True)
    (output / "metrics.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
