import sys
import unittest
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from build_pilot_dataset import soften_luma  # noqa: E402
from dataset_spec import SOFTENING_SIGMA, softening_sigma  # noqa: E402
from metrics import top1_gradient_2d  # noqa: E402


class SofteningGateTests(unittest.TestCase):
    def test_sigma_is_banded_deterministic_and_monotonic(self):
        self.assertEqual(softening_sigma("light", 7), softening_sigma("light", 7))
        self.assertLessEqual(softening_sigma("light", 7), SOFTENING_SIGMA["light"][1])
        self.assertGreaterEqual(softening_sigma("light", 7), SOFTENING_SIGMA["light"][0])
        self.assertLess(softening_sigma("light", 7), softening_sigma("medium", 7))
        self.assertLess(softening_sigma("medium", 7), softening_sigma("heavy", 7))
        self.assertLess(softening_sigma("heavy", 7), softening_sigma("severe", 7))

    def test_soften_luma_uses_float32_round_and_limited_range_clamp(self):
        source = np.full((32, 32), 16, dtype=np.uint8)
        source[16, 16] = 235
        sigma = 0.35

        result = soften_luma(source, sigma)

        expected = np.rint(cv2.GaussianBlur(source.astype(np.float32),
                                            (0, 0), sigma)).clip(16, 235).astype(np.uint8)
        self.assertEqual(result.dtype, np.uint8)
        np.testing.assert_array_equal(result, expected)
        self.assertGreater(int(result.max()), 16)
        self.assertLess(int(result.max()), 235)


    def test_synthetic_sharp_edge_drop_supports_calibrated_range(self):
        source = np.full((64, 64), 16, dtype=np.uint8)
        source[:, 32:] = 235
        roi = (0, 0, 64, 64)
        before = top1_gradient_2d(source.astype(np.float32) / 255.0, roi)
        after = top1_gradient_2d(
            soften_luma(source, 0.5).astype(np.float32) / 255.0, roi)

        drop = 1.0 - after / before
        self.assertGreaterEqual(drop, 0.15)
        self.assertLessEqual(drop, 0.25)

    def test_gate_requires_drop_range_monotonic_bands_and_cas_between_off_and_gt(self):
        from softening_gate import gate_passed

        good = {
            "meanDrop": 0.20,
            "bandDrops": {"light": 0.10, "medium": 0.15, "heavy": 0.22, "severe": 0.30},
            "baselineEdge": {"off": 0.50, "cas": 0.58, "gt": 0.70},
        }
        self.assertTrue(gate_passed(good))
        self.assertFalse(gate_passed({**good, "meanDrop": 0.28}))
        self.assertFalse(gate_passed({**good, "bandDrops": {
            "light": 0.30, "medium": 0.20, "heavy": 0.22, "severe": 0.30}}))
        self.assertFalse(gate_passed({**good, "baselineEdge": {
            "off": 0.50, "cas": 0.48, "gt": 0.70}}))
        self.assertFalse(gate_passed({**good, "baselineEdge": {
            "off": 0.50, "cas": 0.75, "gt": 0.70}}))


if __name__ == "__main__":
    unittest.main()
