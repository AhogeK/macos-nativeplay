#!/usr/bin/env python3
"""Convert EnhancementProbe SDR PNGs back to normalized physical luma."""

from pathlib import Path

import cv2
import numpy as np


def _forward_curve():
    count = 4096
    center, slope = 0.75, 6.5
    offset = 1.0 / (1.0 + np.exp(slope * center))
    scale = 1.0 / (1.0 + np.exp(slope * (center - 1.0))) - offset
    bias = np.log(offset / (1.0 - offset))
    linear = np.arange(count, dtype=np.float64) / (count - 1)
    sigmoid = np.clip(linear**2.4 * scale + offset, 1e-6, 1.0 - 1e-6)
    encoded = np.clip((np.log(sigmoid / (1.0 - sigmoid)) - bias) / slope, 0.0, 1.0)
    return encoded, linear


_ENCODED, _LINEAR = _forward_curve()
_INVERSE = np.interp(np.arange(256, dtype=np.float64) / 255.0, _ENCODED, _LINEAR)


def encode_probe_luma(luma):
    """Apply the probe SDR encode/8-bit-quantize/decode path to normalized luma."""
    encoded = np.interp(luma, _LINEAR, _ENCODED)
    quantized = np.round(np.clip(encoded, 0.0, 1.0) * 255.0).astype(np.uint8)
    return _INVERSE[quantized].astype(np.float32)


def map_model_to_probe_domain(model_luma, degraded_luma, off_probe):
    """Apply the model's encoded delta to the probe-derived Off reference."""
    delta = encode_probe_luma(model_luma) - encode_probe_luma(degraded_luma)
    return np.clip(off_probe + delta, 0.0, 1.0).astype(np.float32)


def load_probe_luma(path):
    """Read an SDR probe PNG (BGR(A), 8-bit) as normalized BT.709 luma."""
    image = cv2.imread(str(path), cv2.IMREAD_UNCHANGED)
    if image is None:
        raise FileNotFoundError(path)
    if image.ndim == 2:
        image = cv2.cvtColor(image, cv2.COLOR_GRAY2BGR)
    if image.shape[2] == 4:
        image = image[..., :3]
    linear = _INVERSE[image]
    return (linear[..., 0] * 0.0722 + linear[..., 1] * 0.7152
            + linear[..., 2] * 0.2126).astype(np.float32)


def probe_luma_paths(directory, count):
    root = Path(directory)
    off = [root / f"frame-{i:03d}-off.png" for i in range(count)]
    cas = [root / f"frame-{i:03d}-classic-clamped-cas-c0.50.png" for i in range(count)]
    return off, cas
