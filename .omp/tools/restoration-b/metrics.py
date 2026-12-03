"""Normalized luma metrics shared by dataset checks and Task 4 gates."""

import subprocess
from pathlib import Path

import numpy as np

PSNR_PEAK = 219.0
ROI = (40, 60, 900, 300)


def normalized_luma(code8):
    return code8 / 255.0


def limited_luma(code8):
    """Map a limited-range 420v luma code to [0, 1]."""
    return (code8 - 16) / 219.0


def mean_abs_error(reference, candidate):
    """Mean absolute code error; inputs are compared as float64, never unsigned bytes."""
    reference = np.asarray(reference, dtype=np.float64)
    candidate = np.asarray(candidate, dtype=np.float64)
    if reference.shape != candidate.shape:
        raise ValueError(f"shape mismatch: {reference.shape} vs {candidate.shape}")
    return float(np.mean(np.abs(reference - candidate)))


def psnr_db(reference, candidate, peak=PSNR_PEAK):
    """20*log10(peak/rmse) on code values; the documented 219-code Y scale is the default."""
    reference = np.asarray(reference, dtype=np.float64)
    candidate = np.asarray(candidate, dtype=np.float64)
    if reference.shape != candidate.shape:
        raise ValueError(f"shape mismatch: {reference.shape} vs {candidate.shape}")
    mse = float(np.mean((reference - candidate) ** 2))
    if mse == 0.0:
        return float("inf")
    return float(20.0 * np.log10(float(peak) / np.sqrt(mse)))


def mean_abs_gradient(values):
    return [abs(b - a) for a, b in zip(values, values[1:])]


def top_gradient(gradients, fraction=0.01):
    if not gradients:
        return 0.0
    count = max(1, int(len(gradients) * fraction))
    ordered = sorted(gradients)
    return sum(ordered[-count:]) / count


def image_luma(path):
    """Decode a PNG as RGB [0, 1] and compute the BT.709 luma used by Task 2A."""
    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(path),
        "-f", "rawvideo", "-pix_fmt", "rgb24", "-",
    ])
    image = np.frombuffer(raw, np.uint8).reshape(1080, 1920, 3).astype(np.float32) / 255.0
    return image[..., 0] * 0.2126 + image[..., 1] * 0.7152 + image[..., 2] * 0.0722


def top1_gradient_2d(luma, roi=ROI):
    x, y, w, h = roi
    region = luma[y:y + h, x:x + w]
    gx = np.abs(np.diff(region, axis=1))
    gy = np.abs(np.diff(region, axis=0))
    gradients = np.concatenate([gx.ravel(), gy.ravel()])
    count = max(1, int(len(gradients) * 0.01))
    return float(np.mean(np.partition(gradients, len(gradients) - count)[-count:]))


def image_top1_gradient(path):
    return top1_gradient_2d(image_luma(Path(path)))
