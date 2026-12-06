#!/usr/bin/env python3
"""Build the Phase B restoration pilot dataset from selected Tears of Steel 4K shots.

All GT/degraded frames are raw limited-range BT.709 420v Y bytes. They are normalized with
(code - 16) / 219. The real Gate 0 sequences remain historical validation-only held-out data.
"""

import argparse
import hashlib
import json
import shutil
import subprocess
from pathlib import Path

import numpy as np
import cv2

from dataset_spec import (
    BASELINE, DEGRADATIONS, HEIGHT, MOTION_SEEDS, OVERLAY_SOURCES, PILOT_LIMITS, SCENES,
    SOFTENING_SIGMA, TEXT_ROIS, TOS_SOURCES, WIDTH, degradation_args, gate0_profile, split_plan,
    softening_sigma,
)
from metrics import limited_luma  # noqa: F401 - documents the shared normalization contract

ROOT = Path(__file__).resolve().parents[3]
DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset"
PILOT = DATASET / "pilot"
HELDOUT = DATASET / "heldout"
SOURCE = DATASET / "sources"
TOS = SOURCE / "tos"
OVERLAYS = SOURCE / "overlays"
GATE0 = ROOT / ".omp/research/restoration/restoration-gate0/gate0"
TASK4 = ROOT / ".omp/research/restoration/restoration-gate0/task4"
FRAMES = 16
Y_BYTES = WIDTH * HEIGHT
FRAME_BYTES = Y_BYTES * 3 // 2
TOS_BASE = "https://download.blender.org/mango/4k/"
ATTRIBUTION = "(CC) Blender Foundation | mango.blender.org"

HELDOUT_SCENES = {
    "hud_text": ("scene1-hud", "gate0-scene1"),
    "saturated_ui": ("scene2-saturated-ui", "gate0-scene2"),
    "dark_gradient": ("scene3-dark", "gate0-scene3"),
    "motion_vegetation": ("scene4-motion", "gate0-scene4"),
}


def run(cmd):
    result = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    if result.returncode != 0:
        raise RuntimeError(f"{' '.join(cmd)}\n{result.stderr}")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def split_nv12(path, out):
    data = path.read_bytes()
    frames = []
    for index in range(min(FRAMES, len(data) // FRAME_BYTES)):
        raw = np.frombuffer(data[index * FRAME_BYTES:index * FRAME_BYTES + Y_BYTES],
                            dtype=np.uint8).clip(16, 235).astype(np.uint8)
        frame = out / f"frame-{index + 1:03d}.y"
        frame.write_bytes(raw.tobytes())
        frames.append(frame)
    return frames


def soften_luma(code, sigma):
    """Blur limited-range luma in float32 and quantize back to uint8 codes."""
    blurred = cv2.GaussianBlur(code.astype(np.float32), (0, 0), sigma)
    return np.rint(blurred).clip(16, 235).astype(np.uint8)



def crop_to_full_rgb(seed):
    vertical = max(1, seed // 3)
    return (
        f"crop=3048:1714:(iw-ow)/2+mod(n*{seed}\\,iw-ow):"
        f"(ih-oh)/2+mod(n*{vertical}\\,ih-oh):exact=1,"
        "scale=1920:1080:flags=lanczos,format=rgb24"
    )


def clip_seed(role, clip):
    return MOTION_SEEDS[role] + 13 * int(clip.rsplit("_", 1)[-1])


def to_limited_yuv():
    return "scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p"


def build_gt(clip_dir, role, scene, clip):
    shot = TOS_SOURCES[role][scene][clip]
    source = TOS / shot
    if not source.exists():
        raise RuntimeError(f"missing 4K source {source}")
    out = clip_dir / "gt"
    out.mkdir(parents=True, exist_ok=True)
    nv12 = out / "gt.nv12"
    seed = clip_seed(role, clip)
    base = crop_to_full_rgb(seed)
    limited = to_limited_yuv()

    if scene in OVERLAY_SOURCES:
        overlay = OVERLAYS / OVERLAY_SOURCES[scene][role]
        if not overlay.exists():
            raise RuntimeError(f"missing overlay {overlay}")
        graph = (f"[0:v]{base}[bg];[1:v]format=rgba[ov];"
                 f"[bg][ov]overlay=x='{40 + seed}+mod(n*{seed}\\,60)':y=60:"
                 f"shortest=1:format=rgb,{limited}[out]")
        cmd = ["ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", "60",
               "-i", str(source), "-loop", "1", "-framerate", "60", "-i", str(overlay),
               "-filter_complex", graph, "-map", "[out]"]
    else:
        cmd = ["ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", "60",
               "-i", str(source), "-vf", f"{base},{limited}"]
    cmd += ["-frames:v", str(FRAMES), "-f", "rawvideo", "-pix_fmt", "nv12", str(nv12)]
    run(cmd)
    frames = split_nv12(nv12, out)
    nv12.unlink()
    return frames, shot


def degrade(clip_dir, band, seed):
    out = clip_dir / "degraded" / band["name"]
    out.mkdir(parents=True, exist_ok=True)
    neutral = out / "neutral.nv12"
    sigma = softening_sigma(band["name"], seed)
    chunks = []
    for path in sorted((clip_dir / "gt").glob("frame-*.y"))[:FRAMES]:
        code = np.fromfile(path, dtype=np.uint8).reshape(HEIGHT, WIDTH)
        chunks.append(soften_luma(code, sigma).tobytes()
                      + bytes([128]) * (WIDTH * HEIGHT // 2))
    neutral.write_bytes(b"".join(chunks))
    encoded = out / "encoded.mp4"
    run([
        "ffmpeg", "-y", "-v", "error",
        "-color_range", "tv", "-colorspace", "bt709",
        "-color_primaries", "bt709", "-color_trc", "bt709",
        "-f", "rawvideo", "-pixel_format", "nv12",
        "-video_size", f"{WIDTH}x{HEIGHT}", "-framerate", "60", "-i", str(neutral),
        *degradation_args(band), "-frames:v", str(FRAMES), str(encoded),
    ])
    decoded = out / "decoded.nv12"
    run([
        "ffmpeg", "-y", "-v", "error", "-i", str(encoded),
        "-frames:v", str(FRAMES), "-f", "rawvideo", "-pix_fmt", "nv12", str(decoded),
    ])
    frames = split_nv12(decoded, out)
    for temporary in (neutral, encoded, decoded):
        temporary.unlink()
    return frames



def build_synthetic():
    plan = split_plan()
    entries = []
    for role in ("train", "validation"):
        for scene in SCENES:
            for clip in plan[role][scene]:
                clip_dir = PILOT / role / scene / clip
                gt_files, shot = build_gt(clip_dir, role, scene, clip)
                for band in DEGRADATIONS:
                    degraded = degrade(clip_dir, band, clip_seed(role, clip))
                    entries.append({
                        "id": f"{role}/{scene}/{clip}/{band['name']}",
                        "role": role,
                        "scene": scene,
                        "clip": clip,
                        "qp": band["qp"],
                        "frames": FRAMES,
                        "scale": "limited_range_420v_luma_16_235_to_0_1",
                        "text_roi": TEXT_ROIS.get(role, {}).get(scene),
                        "license": "CC BY 3.0; attribution required",
                        "source": {"shot": shot, "url": TOS_BASE + shot,
                                   "attribution": ATTRIBUTION},
                        "gt": [str(path.relative_to(DATASET)) for path in gt_files],
                        "gt_sha256": [sha256(path) for path in gt_files],
                        "degraded": [str(path.relative_to(DATASET)) for path in degraded],
                        "degraded_sha256": [sha256(path) for path in degraded],
                    })
    return entries


def build_heldout():
    plan = split_plan()
    entries = []
    for scene in SCENES:
        packet_name, frame_name = HELDOUT_SCENES[scene]
        for clip in plan["heldout"][scene]:
            source_dir = TASK4 / frame_name
            dest = HELDOUT / clip
            dest.mkdir(parents=True, exist_ok=True)
            shutil.copy2(GATE0 / packet_name / "packets.jsonl", dest / "packets.jsonl")
            meta = json.loads((source_dir / "meta.json").read_text())
            meta["pixelFormat"] = 875704438  # SDR decoder requests 420v, not 420f
            (dest / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")
            packets = [json.loads(line) for line in
                       (dest / "packets.jsonl").read_text().splitlines() if line.strip()]
            frames = sorted(source_dir.glob("frame-*.bin"))[:len(packets)]
            with (dest / "index.jsonl").open("w") as handle:
                for frame, packet in zip(frames, packets):
                    handle.write(json.dumps({
                        "scene": scene,
                        "clip": clip,
                        "frame": str(frame.relative_to(ROOT)),
                        "frame_sha256": sha256(frame),
                        "packet": packet,
                    }) + "\n")
            entries.append({
                "id": f"heldout/{clip}",
                "role": "heldout",
                "scene": scene,
                "clip": clip,
                "frames": len(frames),
                "profile": gate0_profile(dest / "packets.jsonl"),
                "capture": "2026-12-02 historical Gate 0; captured before Task 1 token fix",
                "status": "temporary held-out; validation only; do not redistribute",
            })
    return entries


def set_dataset_root(root):
    global DATASET, PILOT, HELDOUT
    DATASET = Path(root)
    PILOT = DATASET / "pilot"
    HELDOUT = DATASET / "heldout"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(DATASET))
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    set_dataset_root(Path(args.root))
    if PILOT.exists() and not args.force:
        raise SystemExit(f"pilot already exists: {PILOT}; pass --force only for a scratch root")
    if PILOT.exists():
        shutil.rmtree(PILOT)
    PILOT.mkdir(parents=True)
    manifest = {
        "version": 5,
        "scope": "1080p60 SDR limited-range BT.709 420v luma restoration with layered softening",
        "pilot_limits": PILOT_LIMITS,
        "scale": "raw Y codes [16, 235] normalized by (code - 16) / 219",
        "softeningSigma": SOFTENING_SIGMA,
        "baseline": BASELINE,
        "attribution": ATTRIBUTION,
        "text_rois": TEXT_ROIS,
        "encoder": {
            "codec": "libx265",
            "params": "bframes=0:rc-lookahead=0:b-adapt=0:scenecut=0:keyint=60:min-keyint=60:open-gop=0",
            "color": "bt709 tv range; raw Y extracted without range stretch",
            "rule": "packet bytes configure degradation bands only; never a model feature",
        },
        "pairs": build_synthetic() + build_heldout(),
    }
    DATASET.mkdir(parents=True, exist_ok=True)
    (DATASET / "dataset.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"dataset pairs: {len(manifest['pairs'])} entries; manifest {DATASET / 'dataset.json'}")


if __name__ == "__main__":
    main()
