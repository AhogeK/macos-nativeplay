"""Train/inference-identical local 3x3 clamp helpers for Clamp-First v3."""

import torch
from torch.nn import functional as F

CLAMP_MODES = ("none", "zero", "gated", "constant")
MAX_MARGIN = 4.0 / 219.0
GATE_LOW = 0.04
GATE_HIGH = 0.18


def local_envelope(x):
    """Return clamped-edge 3x3 min/max envelopes for limited-luma tensors."""
    padded = F.pad(x, (1, 1, 1, 1), mode="replicate")
    hi = F.max_pool2d(padded, 3, stride=1, padding=0)
    lo = -F.max_pool2d(-padded, 3, stride=1, padding=0)
    return lo, hi


def smoothstep(edge0, edge1, x):
    """Torch smoothstep used by the gated margin."""
    t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def margin_for(mode, lo, hi):
    """Return per-pixel clamp margin in normalized limited-luma units."""
    if mode == "none":
        return torch.full_like(lo, float("inf"))
    if mode == "zero":
        return torch.zeros_like(lo)
    if mode == "constant":
        return torch.full_like(lo, MAX_MARGIN)
    if mode == "gated":
        return MAX_MARGIN * smoothstep(GATE_LOW, GATE_HIGH, hi - lo)
    raise ValueError(mode)


def clamp_output(raw, lo, hi, margin):
    """Exact forward hard clamp with straight-through backward."""
    low = lo - margin
    high = hi + margin
    clamped = torch.clamp(raw, low, high)
    return raw + (clamped - raw).detach()


def clamp_penalty(raw, lo, hi, margin):
    """Small hinge penalty that keeps raw from drifting outside the envelope."""
    low = lo - margin
    high = hi + margin
    return F.relu(raw - high).mean() + F.relu(low - raw).mean()
