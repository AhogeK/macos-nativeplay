import sys
import unittest
import tempfile
from pathlib import Path
from unittest import mock

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

try:
    import torch
    from train import (ResidualCNN, baseline_frame_plan, compute_loss, local_overshoot,
                       norm_limited, psnr_db, top1_gradient_2d)
except ImportError:
    torch = None


class TrainerImportTests(unittest.TestCase):
    def test_gradient_metric_is_available_for_validation(self):
        self.assertTrue(callable(top1_gradient_2d))


@unittest.skipIf(torch is None, "PyTorch is not installed in this interpreter")
class TrainContractTests(unittest.TestCase):
    def test_residual_model_starts_with_nonzero_head_and_no_batchnorm(self):
        model = ResidualCNN("tiny")

        self.assertFalse(any(isinstance(layer, torch.nn.modules.batchnorm._BatchNorm)
                             for layer in model.modules()))
        head_std = float(model.head.weight.detach().std())
        self.assertGreater(head_std, 0.0)
        self.assertLess(head_std, 0.05)
        self.assertTrue(torch.equal(model.head.bias.detach(), torch.zeros_like(model.head.bias)))

    def test_base5_has_five_24_channel_convolutions(self):
        model = ResidualCNN("base5")
        convolutions = [layer for layer in model.modules() if isinstance(layer, torch.nn.Conv2d)]
        body_convolutions = [layer for layer in model.body if isinstance(layer, torch.nn.Conv2d)]

        self.assertEqual(len(convolutions), 5)
        self.assertEqual(len(body_convolutions), 4)
        self.assertTrue(all(layer.out_channels == 24 for layer in body_convolutions))
        self.assertGreater(sum(p.numel() for p in model.parameters()), 10000)

    def test_default_baselines_path_is_defined(self):
        import train

        self.assertEqual(Path(train.BASELINES).name, "baselines.json")

    def test_highfreq_loss_scales_with_gradient_weight(self):
        torch.manual_seed(7)
        target = torch.zeros(1, 1, 32, 32)
        prediction = torch.nn.ReLU()(torch.randn(1, 1, 32, 32))
        l1 = compute_loss(prediction, target, "l1")

        self.assertAlmostEqual(float(compute_loss(prediction, target, "l1_highfreq", 0.0)),
                               float(l1), places=6)
        for weight in (0.5, 1.0, 2.0):
            self.assertGreater(float(compute_loss(prediction, target,
                                                  "l1_highfreq", weight)), float(l1))


    def test_manifest_root_controls_y_loading(self):
        import json

        import train

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            y_path = root / "custom.y"
            expected = np.arange(1920 * 1080, dtype=np.uint8).reshape(1080, 1920)
            y_path.write_bytes(expected.tobytes())
            manifest = {"pairs": [{
                "id": "custom", "role": "train", "scene": "hud_text", "qp": 22,
                "frames": 1, "gt": ["custom.y"], "degraded": ["custom.y"],
                "text_roi": None,
            }]}
            path = root / "dataset.json"
            path.write_text(json.dumps(manifest))

            pairs = train.load_pairs(path, "train")

            np.testing.assert_array_equal(train.cached_y(pairs[0].gt[0]), expected)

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

    def test_baselines_manifest_must_match_training_manifest(self):
        import json

        import train

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "dataset.json"
            manifest.write_text(json.dumps({"pairs": []}))
            baselines = root / "baselines.json"
            baselines.write_text(json.dumps({"manifest": str(root / "other.json")}))

            with self.assertRaises(ValueError):
                train.load_baselines(baselines, manifest)

    def test_validate_full_uses_manifest_text_roi(self):
        import train

        pair = train.Pair(
            id="roi", role="validation", scene="hud_text", qp=22, frames=1,
            gt=("gt.y",), degraded=("degraded.y",), text_roi=(1140, 250, 780, 300))
        blank = np.zeros((1080, 1920), dtype=np.float32)
        shapes = []

        def record(candidate, reference, peak=1.0):
            shapes.append(candidate.shape)
            return 1.0

        with mock.patch.object(train, "cached_y", return_value=blank), \
                mock.patch.object(train, "psnr_db", side_effect=record):
            train.validate_full(train.ResidualCNN("tiny"), [pair], "cpu", frames=(0,))

        self.assertEqual(shapes, [(1080, 1920), (300, 780)])

    def test_clamp_mode_model_clamps_full_prediction(self):
        model = ResidualCNN("base5", clamp_mode="zero")
        with torch.no_grad():
            for layer in model.body:
                if isinstance(layer, torch.nn.Conv2d):
                    layer.weight.zero_()
                    layer.bias.fill_(1.0)
            model.head.weight.fill_(1.0)
            model.head.bias.zero_()
        source = torch.full((1, 1, 8, 8), 0.3)

        output = model(source)

        self.assertLess(float((output - source).abs().max()), 1e-4)

    def test_checkpoint_payload_includes_clamp_mode(self):
        import argparse

        import train

        args = argparse.Namespace(clamp_mode="gated", arch="base5", loss="l1_highfreq")
        payload = train.checkpoint_payload({"w": torch.zeros(1)}, args, 4, 1.5)

        self.assertEqual(payload["clampMode"], "gated")
        self.assertEqual(payload["bestEpoch"], 4)
        self.assertEqual(payload["arch"], "base5")

    def test_model_from_checkpoint_restores_clamp_mode(self):
        import train

        source = ResidualCNN("base5")
        checkpoint = {
            "arch": "base5", "clampMode": "constant",
            "state_dict": {key: value.clone() for key, value in source.state_dict().items()}}

        restored = train.model_from_checkpoint(checkpoint, "cpu")

        self.assertEqual(restored.clamp_mode, "constant")

    def test_aggregate_includes_v3_overshoot_metrics(self):
        import train

        row = {key: 0.0 for key in train.AGGREGATE_KEYS}
        row["ringingFrac"] = 0.01
        row["ringingMaxCodes"] = 8.0
        row["envelopeFrac"] = 0.02
        row["envelopeMaxCodes"] = 4.0

        result = train.aggregate([row])

        self.assertEqual(result["ringingFrac"], 0.01)
        self.assertEqual(result["envelopeMaxCodes"], 4.0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
