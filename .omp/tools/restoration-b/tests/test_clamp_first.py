import sys
import unittest
from pathlib import Path

import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from clamp_first import (clamp_output, clamp_penalty, local_envelope,  # noqa: E402
                         margin_for, smoothstep)


class ClampFirstTests(unittest.TestCase):
    def test_local_envelope_uses_replicate_padding_at_border(self):
        x = torch.full((1, 1, 3, 3), 0.2)

        lo, hi = local_envelope(x)

        self.assertTrue(torch.allclose(lo, torch.full_like(lo, 0.2)))
        self.assertTrue(torch.allclose(hi, torch.full_like(hi, 0.2)))

    def test_margin_modes_and_contrast_gate(self):
        lo = torch.full((1, 1, 2, 2), 0.1)
        flat = torch.full_like(lo, 0.12)
        sharp = torch.full_like(lo, 0.30)

        self.assertTrue(torch.equal(margin_for("zero", lo, flat), torch.zeros_like(lo)))
        self.assertTrue(torch.equal(margin_for("gated", lo, flat), torch.zeros_like(lo)))
        self.assertAlmostEqual(float(margin_for("gated", lo, sharp)[0, 0, 0, 0]), 4 / 219)
        self.assertAlmostEqual(float(margin_for("constant", lo, flat)[0, 0, 0, 0]), 4 / 219)

    def test_smoothstep_uses_exact_gate_edges(self):
        self.assertAlmostEqual(float(smoothstep(0.04, 0.18, torch.tensor(0.04))), 0.0)
        self.assertAlmostEqual(float(smoothstep(0.04, 0.18, torch.tensor(0.18))), 1.0)

    def test_clamp_output_is_bounded_and_keeps_ste_gradient(self):
        raw = torch.tensor([[[[0.0, 2.0]]]], requires_grad=True)
        lo = torch.tensor([[[[0.1, 0.1]]]])
        hi = torch.tensor([[[[0.3, 0.3]]]])
        margin = torch.full_like(lo, 4 / 219)

        out = clamp_output(raw, lo, hi, margin)
        out.sum().backward()

        self.assertLessEqual(float(out.max()), 0.3 + 4 / 219 + 1e-6)
        self.assertGreaterEqual(float(out.min()), 0.1 - 4 / 219 - 1e-6)
        self.assertTrue(torch.allclose(raw.grad, torch.ones_like(raw)))

    def test_penalty_is_zero_inside_and_positive_outside(self):
        lo = torch.tensor([[[[0.1, 0.1]]]])
        hi = torch.tensor([[[[0.3, 0.3]]]])
        margin = torch.zeros_like(lo)

        inside = clamp_penalty(torch.tensor([[[[0.2, 0.2]]]]), lo, hi, margin)
        outside = clamp_penalty(torch.tensor([[[[0.5, 0.0]]]]), lo, hi, margin)

        self.assertAlmostEqual(float(inside), 0.0)
        self.assertGreater(float(outside), 0.0)


if __name__ == "__main__":
    unittest.main()
