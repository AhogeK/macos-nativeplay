import json
import sys
import unittest
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from audit_dataset import load_y  # noqa: E402
from metrics import (  # noqa: E402
    image_top1_gradient, limited_luma, mean_abs_error, psnr_db, top_gradient,
)
from dataset_spec import (  # noqa: E402
    DEGRADATIONS, SCENES, TEXT_ROIS, degradation_args, split_plan,
)


class DatasetSpecTests(unittest.TestCase):
    def test_degradation_bands_disable_b_frames_and_cover_quality_range(self):
        qps = [band["qp"] for band in DEGRADATIONS]

        self.assertEqual(qps, [22, 28, 34, 40])
        for band in DEGRADATIONS:
            args = " ".join(degradation_args(band))
            self.assertIn("bframes=0", args)
            self.assertIn("rc-lookahead=0", args)
            self.assertIn("b-adapt=0", args)
            self.assertIn("scenecut=0", args)
            self.assertIn("-color_range tv", args)
            self.assertIn("-colorspace bt709", args)

    def test_split_keeps_heldout_clips_out_of_training(self):
        plan = split_plan()
        clips = lambda role: {clip for group in plan[role].values() for clip in group}

        self.assertFalse(clips("train") & clips("heldout"))
        self.assertFalse(clips("validation") & clips("heldout"))
        for scene in SCENES:
            self.assertIn(scene, plan["train"])
            self.assertIn(scene, plan["validation"])

    def test_train_validation_hashes_are_disjoint(self):
        manifest = ROOT / ".omp/research/20261203-restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]

        for scene in SCENES:
            train = [p for p in pairs if p["role"] == "train" and p["scene"] == scene]
            validation = [p for p in pairs if p["role"] == "validation" and p["scene"] == scene]
            self.assertTrue(train and validation)
            train_gt = {h for p in train for h in p["gt_sha256"]}
            val_gt = {h for p in validation for h in p["gt_sha256"]}
            train_deg = {h for p in train for h in p["degraded_sha256"]}
            val_deg = {h for p in validation for h in p["degraded_sha256"]}
            self.assertFalse(train_gt & val_gt, scene)
            self.assertFalse(train_deg & val_deg, scene)

    def test_degraded_frames_are_dynamic(self):
        manifest = ROOT / ".omp/research/20261203-restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]

        for pair in pairs:
            if pair["role"] == "heldout":
                continue
            self.assertEqual(len(set(pair["degraded_sha256"])), pair["frames"], pair["id"])

    def test_gt_frames_use_limited_range_luma(self):
        manifest = ROOT / ".omp/research/20261203-restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]
        data_root = ROOT / ".omp/research/20261203-restoration-b/dataset"
        samples = 0

        for pair in pairs:
            if pair["role"] == "heldout":
                continue
            for relative in pair["gt"] + pair["degraded"]:
                data = (data_root / relative).read_bytes()
                self.assertGreaterEqual(min(data), 16, relative)
                self.assertLessEqual(max(data), 235, relative)
                samples += 1
        self.assertGreater(samples, 0)

    def test_limited_range_luma_maps_420v_codes(self):
        self.assertEqual(limited_luma(16), 0.0)
        self.assertEqual(limited_luma(235), 1.0)
        self.assertAlmostEqual(limited_luma(128), 112 / 219)

    def test_top1_gradient_reproduces_task2a_baseline(self):
        cas = (ROOT / ".omp/research/20261203-restoration-b/early-stop/"
               "hevc-classicClampedCas/frame-000-classic-clamped-cas-c0.50.png")
        gt = ROOT / ".omp/research/20261202-1445-1080p-restore/task4/gt-000.png"

        self.assertAlmostEqual(image_top1_gradient(cas), 0.6081, places=4)
        self.assertAlmostEqual(image_top1_gradient(gt), 0.7051, places=4)



    def test_hud_text_gt_reaches_limited_range_white(self):
        manifest = ROOT / ".omp/research/20261203-restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]
        data_root = ROOT / ".omp/research/20261203-restoration-b/dataset"
        peaks = []

        for pair in pairs:
            if pair["role"] == "heldout" or pair["scene"] != "hud_text":
                continue
            for relative in pair["gt"]:
                peaks.append(int(np.fromfile(data_root / relative, dtype=np.uint8).max()))

        self.assertTrue(peaks)
        self.assertGreaterEqual(max(peaks), 230)
        self.assertLessEqual(max(peaks), 235)

    def test_text_rois_contain_rendered_text(self):
        manifest = ROOT / ".omp/research/20261203-restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]
        data_root = ROOT / ".omp/research/20261203-restoration-b/dataset"
        checked = 0

        for pair in pairs:
            if pair["role"] == "heldout" or pair["scene"] not in TEXT_ROIS[pair["role"]]:
                continue
            x, y, w, h = TEXT_ROIS[pair["role"]][pair["scene"]]
            luma = np.fromfile(data_root / pair["gt"][0], dtype=np.uint8).reshape(1080, 1920)
            bright = int((luma[y:y + h, x:x + w] >= 230).sum())
            self.assertGreaterEqual(bright, 1000, pair["id"])
            checked += 1
        self.assertEqual(checked, 16)

    def test_psnr_matches_known_error_without_unsigned_underflow(self):
        reference = np.full((4, 4), 16, dtype=np.uint8)
        expected = 20 * np.log10(219 / 10)

        self.assertAlmostEqual(psnr_db(reference, reference + 10), expected)
        self.assertAlmostEqual(psnr_db(reference, reference - 10), expected)
        self.assertEqual(mean_abs_error(reference, reference - 10), 10.0)

    def test_y_loader_keeps_full_eight_bit_frames(self):
        manifest = ROOT / ".omp/research/20261203-restoration-b/dataset/dataset.json"
        pair = next(p for p in json.loads(manifest.read_text())["pairs"]
                    if p["role"] == "train" and p["scene"] == "hud_text" and p["qp"] == 22)
        codes = load_y(pair["gt"][0])

        self.assertEqual(codes.dtype, np.uint8)
        self.assertEqual(codes.size, 1920 * 1080)


if __name__ == "__main__":
    unittest.main(verbosity=2)
