import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from temporal_probe import (fusion_confidence, read_luma, temporal_fuse,  # noqa: E402
                            warp_to_current)


class TemporalProbeTests(unittest.TestCase):
    def test_read_luma_uses_row_stride_not_padding(self):
        width, height, stride = 4, 3, 6
        payload = bytearray()
        for row in range(height):
            payload += bytes([row * 10 + col for col in range(width)])
            payload += b"\xaa" * (stride - width)
        payload += b"\xff" * 32  # chroma must not enter the luma plane
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "frame.bin"
            path.write_bytes(payload)
            luma = read_luma(path, width, height, stride)

        expected = np.array([[row * 10 + col for col in range(width)]
                             for row in range(height)], dtype=np.uint8)
        np.testing.assert_array_equal(luma, expected)

    def test_warp_to_current_maps_rightward_flow_backwards(self):
        previous = np.zeros((32, 32), dtype=np.float32)
        previous[14:17, 10:13] = 1.0
        flow = np.zeros((32, 32, 2), dtype=np.float32)
        flow[..., 0] = 4.0

        warped = warp_to_current(previous, flow)

        x = int(np.unravel_index(int(np.argmax(warped)), warped.shape)[1])
        self.assertEqual(x, 14)

    def test_fusion_confidence_rejects_disagreement(self):
        current = np.full((8, 8), 0.5, dtype=np.float32)
        near = np.full_like(current, 0.5)
        far = np.full_like(current, 0.9)

        self.assertGreater(fusion_confidence(current, near).mean(), 0.99)
        self.assertLess(fusion_confidence(current, far).mean(), 0.01)

    def test_zero_strength_is_identity(self):
        current = np.linspace(0, 1, 64, dtype=np.float32).reshape(8, 8)

        result = temporal_fuse(current, [np.flip(current)], strength=0.0)

        np.testing.assert_array_equal(result, current)

    def test_fusion_stays_inside_current_three_by_three_envelope(self):
        current = np.array([[0.1, 0.7, 0.1] * 3, [0.7, 0.1, 0.7] * 3,
                            [0.1, 0.7, 0.1] * 3], dtype=np.float32)
        aligned = [np.ones_like(current), np.zeros_like(current)]

        result = temporal_fuse(current, aligned, strength=0.8)

        padded = np.pad(current, 1, mode="edge")
        lo = np.minimum.reduce([padded[:-2, :-2], padded[:-2, 1:-1], padded[:-2, 2:],
                                padded[1:-1, :-2], padded[1:-1, 1:-1], padded[1:-1, 2:],
                                padded[2:, :-2], padded[2:, 1:-1], padded[2:, 2:]])
        hi = np.maximum.reduce([padded[:-2, :-2], padded[:-2, 1:-1], padded[:-2, 2:],
                                padded[1:-1, :-2], padded[1:-1, 1:-1], padded[1:-1, 2:],
                                padded[2:, :-2], padded[2:, 1:-1], padded[2:, 2:]])
        self.assertGreaterEqual(float(result.min() - lo.min()), -1e-6)
        self.assertLessEqual(float(result.max() - hi.max()), 1e-6)


if __name__ == "__main__":
    unittest.main()
