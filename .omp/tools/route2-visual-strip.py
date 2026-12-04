#!/usr/bin/env python3
"""Build side-by-side raw-420v PNG/video strips for route 2 visual arbitration."""
import argparse
import subprocess
from pathlib import Path

import cv2
import numpy as np

WIDTH, HEIGHT = 1920, 1080
Y_BYTES = WIDTH * HEIGHT
C_BYTES = WIDTH * (HEIGHT // 2)


def read_420v(directory: Path, index: int) -> np.ndarray:
    y = np.fromfile(directory / f"frame-{index:03d}-y.bin", dtype=np.uint8, count=Y_BYTES)
    c = np.fromfile(directory / f"frame-{index:03d}-c.bin", dtype=np.uint8, count=C_BYTES)
    if y.size != Y_BYTES or c.size != C_BYTES:
        raise ValueError(f"short raw frame in {directory} frame {index}")
    yf = y.reshape(HEIGHT, WIDTH).astype(np.float32)
    cbcr = c.reshape(HEIGHT // 2, WIDTH // 2, 2).astype(np.float32)
    cb = cv2.resize(cbcr[:, :, 0], (WIDTH, HEIGHT), interpolation=cv2.INTER_LINEAR)
    cr = cv2.resize(cbcr[:, :, 1], (WIDTH, HEIGHT), interpolation=cv2.INTER_LINEAR)
    yy = (yf - 16.0) / 219.0
    bb = (cb - 128.0) / 224.0
    rr = (cr - 128.0) / 224.0
    rgb = np.stack([
        yy + 1.5748 * rr,
        yy - 0.187324 * bb - 0.468124 * rr,
        yy + 1.8556 * bb,
    ], axis=-1)
    return np.clip(rgb * 255.0 + 0.5, 0, 255).astype(np.uint8)


def count_frames(directory: Path, requested: int | None) -> int:
    found = sorted(directory.glob("frame-*-y.bin"))
    if not found:
        raise ValueError(f"no frame-*-y.bin in {directory}")
    return len(found) if requested is None else min(requested, len(found))


def write_video(images: list[np.ndarray], path: Path, fps: int) -> None:
    if not images:
        return
    height, width = images[0].shape[:2]
    fourcc = cv2.VideoWriter_fourcc(*"mp4v")
    writer = cv2.VideoWriter(str(path), fourcc, fps, (width, height))
    for image in images:
        writer.write(cv2.cvtColor(image, cv2.COLOR_RGB2BGR))
    writer.release()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repeat", required=True)
    parser.add_argument("--apple", default=None)
    parser.add_argument("--warp", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--frames", type=int)
    args = parser.parse_args()

    repeat_dir = Path(args.repeat)
    apple_dir = Path(args.apple) if args.apple else None
    warp_dir, out_dir = Path(args.warp), Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    counts = [count_frames(repeat_dir, args.frames), count_frames(warp_dir, args.frames)]
    if apple_dir:
        counts.append(count_frames(apple_dir, args.frames))
    count = min(counts)
    if count <= 0:
        raise SystemExit("no comparable frames")

    strip_images = []
    for index in range(count):
        repeat = read_420v(repeat_dir, index)
        apple = read_420v(apple_dir, index) if apple_dir else repeat
        warp = read_420v(warp_dir, index)
        cv2.imwrite(str(out_dir / f"repeat-{index:03d}.png"),
                    cv2.cvtColor(repeat, cv2.COLOR_RGB2BGR))
        cv2.imwrite(str(out_dir / f"apple-{index:03d}.png"),
                    cv2.cvtColor(apple, cv2.COLOR_RGB2BGR))
        cv2.imwrite(str(out_dir / f"warp-{index:03d}.png"),
                    cv2.cvtColor(warp, cv2.COLOR_RGB2BGR))
        parts = [repeat, apple, warp] if apple_dir else [repeat, warp]
        strip = np.hstack(parts)
        cv2.imwrite(str(out_dir / f"strip-{index:03d}.png"),
                    cv2.cvtColor(strip, cv2.COLOR_RGB2BGR))
        cv2.imwrite(str(out_dir / f"crop-hud-{index:03d}.png"),
                    cv2.cvtColor(strip[60:360, 0:1800], cv2.COLOR_RGB2BGR))
        cv2.imwrite(str(out_dir / f"crop-motion-{index:03d}.png"),
                    cv2.cvtColor(strip[240:840, 1200:3000], cv2.COLOR_RGB2BGR))
        strip_images.append(strip)

    write_video(strip_images, out_dir / "repeat-apple-warp-120fps.mp4", 120)
    write_video(strip_images, out_dir / "repeat-apple-warp-halfspeed-60fps.mp4", 60)


if __name__ == "__main__":
    main()
