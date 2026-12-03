import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

try:
    import torch
    from train import ResidualCNN, baseline_frame_plan, local_overshoot, norm_limited, psnr_db
except ImportError:
    torch = None


@unittest.skipIf(torch is None, "PyTorch is not installed in this interpreter")
class TrainContractTests(unittest.TestCase):
    def test_residual_model_starts_identity_and_has_no_batchnorm(self):
        model = ResidualCNN("tiny")

        self.assertFalse(any(isinstance(layer, torch.nn.modules.batchnorm._BatchNorm)
                             for layer in model.modules()))
        source = torch.zeros(1, 1, 32, 32)
        self.assertTrue(torch.equal(model(source), source))


    def test_wide_model_is_larger_still_identity_and_has_no_batchnorm(self):
        model = ResidualCNN("wide")
        source = torch.zeros(1, 1, 8, 8)

        self.assertFalse(any(isinstance(layer, torch.nn.BatchNorm2d)
                             for layer in model.modules()))
        self.assertGreater(sum(p.numel() for p in model.parameters()), 20000)
        self.assertTrue(torch.equal(model(source), source))


    def test_validation_sample_spans_all_qp_bands(self):
        import json

        import train

        manifest = json.loads((train.DATASET / "dataset.json").read_text())
        pairs = train.load_pairs(manifest, "validation")
        sample = train.select_validation_pairs(pairs)

        self.assertEqual(len(sample), 16)
        self.assertEqual(len({pair.scene for pair in sample}), 4)
        self.assertEqual({pair.qp for pair in sample}, {22, 28, 34, 40})

    def test_limited_range_normalization_is_deterministic(self):
        codes = np.array([16, 128, 235, 0, 255], dtype=np.uint8)

        result = norm_limited(codes)

        np.testing.assert_allclose(result[:3], [0.0, 112 / 219, 1.0])
        self.assertEqual(float(result[3]), 0.0)
        self.assertEqual(float(result[4]), 1.0)

    def test_psnr_uses_peak_over_rmse(self):
        reference = np.zeros((8, 8), dtype=np.float32)
        candidate = np.full((8, 8), 0.1, dtype=np.float32)

        self.assertAlmostEqual(psnr_db(candidate, reference, 1.0), 20.0, places=6)

    def test_patch_dataset_length_matches_requested_steps(self):
        import json

        import train

        manifest = json.loads((train.DATASET / "dataset.json").read_text())
        pairs = train.load_pairs(manifest, "train")[:2]
        dataset = train.PatchDataset(pairs, patch=32, steps=100, batch=16,
                                     patches_per_frame=2, seed=7)

        self.assertEqual(len(dataset), 1600)

    def test_cosine_scheduler_decays_learning_rate(self):
        import train

        model = ResidualCNN("tiny")
        optimizer = torch.optim.Adam(model.parameters(), lr=1e-3)
        scheduler = train.make_cosine_scheduler(optimizer, epochs=10)
        initial = optimizer.param_groups[0]["lr"]

        for _ in range(10):
            scheduler.step()

        self.assertLess(optimizer.param_groups[0]["lr"], initial)

    def test_overshoot_reports_limited_range_codes(self):
        reference = np.full((5, 5), 0.5, dtype=np.float32)
        candidate = np.full((5, 5), 0.5 + 1.0 / 219.0, dtype=np.float32)

        result = local_overshoot(candidate, reference, roi=(1, 1, 3, 3), peak=219.0)

        self.assertAlmostEqual(result["maxCodes"], 1.0, places=4)

    def test_baseline_frame_plan_maps_png_positions_to_manifest_frames(self):
        import train  # noqa: F401 - import contract checked above

        baseline = {"offPng": ["a", "b"], "frameIndices": [0, 15]}

        self.assertEqual(baseline_frame_plan(baseline, 2, False), [(0, 0), (1, 15)])


if __name__ == "__main__":
    unittest.main(verbosity=2)
