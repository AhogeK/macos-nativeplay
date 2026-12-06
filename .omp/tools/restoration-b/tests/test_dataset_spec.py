import json
import sys
import unittest
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

LOCKED_DATASET = (ROOT / ".omp/research/restoration/restoration-b/"
                  "dataset-softened-calibrated/dataset.json")
from audit_dataset import load_y  # noqa: E402
from metrics import (  # noqa: E402
    image_top1_gradient, limited_luma, mean_abs_error, psnr_db, top_gradient,
)
from probe_luma import encode_probe_luma, map_model_to_probe_domain  # noqa: E402
from dataset_spec import (  # noqa: E402
    DEGRADATIONS, SCENES, TEXT_ROIS, TOS_SOURCES, degradation_args, split_plan,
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


    def test_plan_uses_24_distinct_shots_evenly(self):
        plan = split_plan()
        shots = [TOS_SOURCES[role][scene][clip]
                 for role in ("train", "validation")
                 for scene in SCENES
                 for clip in plan[role][scene]]

        self.assertEqual(len(shots), 24)
        self.assertEqual(len(set(shots)), 24)
        for scene in SCENES:
            self.assertEqual(len(plan["train"][scene]), 4, scene)
            self.assertEqual(len(plan["validation"][scene]), 2, scene)

    def test_train_validation_hashes_are_disjoint(self):
        manifest = ROOT / ".omp/research/restoration/restoration-b/dataset/dataset.json"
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
        manifest = ROOT / ".omp/research/restoration/restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]

        for pair in pairs:
            if pair["role"] == "heldout":
                continue
            self.assertGreaterEqual(len(set(pair["gt_sha256"])),
                                    pair["frames"] - 3, pair["id"])
            self.assertGreaterEqual(len(set(pair["degraded_sha256"])),
                                    pair["frames"] - 2, pair["id"])

    def test_gt_frames_use_limited_range_luma(self):
        manifest = ROOT / ".omp/research/restoration/restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]
        data_root = ROOT / ".omp/research/restoration/restoration-b/dataset"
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

    def test_probe_encode_decode_round_trip_is_bounded_by_8bit_quantization(self):
        luma = np.linspace(0.0, 1.0, 256, dtype=np.float32).reshape(16, 16)

        decoded = encode_probe_luma(luma)

        self.assertLessEqual(float(np.max(np.abs(decoded - luma))), 0.02)

    def test_model_probe_map_is_identity_for_identical_luma(self):
        degraded = np.array([0.2, 0.5, 0.8], dtype=np.float32)
        off_probe = np.array([0.1, 0.5, 0.9], dtype=np.float32)

        mapped = map_model_to_probe_domain(degraded, degraded, off_probe)

        np.testing.assert_array_equal(mapped, off_probe)

    def test_model_probe_map_clips_to_unit_interval(self):
        degraded = np.array([0.5], dtype=np.float32)
        model = np.array([1.0], dtype=np.float32)
        off_probe = np.array([0.99], dtype=np.float32)

        mapped = map_model_to_probe_domain(model, degraded, off_probe)

        self.assertLessEqual(float(mapped.max()), 1.0)
        self.assertGreaterEqual(float(mapped.min()), 0.0)

    def test_limited_range_luma_maps_420v_codes(self):
        self.assertEqual(limited_luma(16), 0.0)
        self.assertEqual(limited_luma(235), 1.0)
        self.assertAlmostEqual(limited_luma(128), 112 / 219)

    def test_top1_gradient_reproduces_task2a_baseline(self):
        cas = (ROOT / ".omp/research/restoration/restoration-b/early-stop/"
               "hevc-classicClampedCas/frame-000-classic-clamped-cas-c0.50.png")
        gt = ROOT / ".omp/research/restoration/restoration-gate0/task4/gt-000.png"

        self.assertAlmostEqual(image_top1_gradient(cas), 0.6081, places=4)
        self.assertAlmostEqual(image_top1_gradient(gt), 0.7051, places=4)



    def test_hud_text_gt_reaches_limited_range_white(self):
        manifest = ROOT / ".omp/research/restoration/restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]
        data_root = ROOT / ".omp/research/restoration/restoration-b/dataset"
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
        manifest = ROOT / ".omp/research/restoration/restoration-b/dataset/dataset.json"
        pairs = json.loads(manifest.read_text())["pairs"]
        data_root = ROOT / ".omp/research/restoration/restoration-b/dataset"
        checked = 0

        for pair in pairs:
            if pair["role"] == "heldout" or pair["scene"] not in TEXT_ROIS[pair["role"]]:
                continue
            x, y, w, h = TEXT_ROIS[pair["role"]][pair["scene"]]
            luma = np.fromfile(data_root / pair["gt"][0], dtype=np.uint8).reshape(1080, 1920)
            bright = int((luma[y:y + h, x:x + w] >= 230).sum())
            self.assertGreaterEqual(bright, 1000, pair["id"])
            checked += 1
        self.assertEqual(checked, 48)

    def test_psnr_matches_known_error_without_unsigned_underflow(self):
        reference = np.full((4, 4), 16, dtype=np.uint8)
        expected = 20 * np.log10(219 / 10)

        self.assertAlmostEqual(psnr_db(reference, reference + 10), expected)
        self.assertAlmostEqual(psnr_db(reference, reference - 10), expected)
        self.assertEqual(mean_abs_error(reference, reference - 10), 10.0)

    def test_y_loader_keeps_full_eight_bit_frames(self):
        manifest = ROOT / ".omp/research/restoration/restoration-b/dataset/dataset.json"
        pair = next(p for p in json.loads(manifest.read_text())["pairs"]
                    if p["role"] == "train" and p["scene"] == "hud_text" and p["qp"] == 22)
        codes = load_y(pair["gt"][0])

        self.assertEqual(codes.dtype, np.uint8)
        self.assertEqual(codes.size, 1920 * 1080)


    def test_heldout_fixtures_use_video_range_metadata(self):
        root = ROOT / ".omp/research/restoration/restoration-b/dataset/heldout"
        metas = [json.loads(path.read_text()) for path in root.glob("*/meta.json")]

        self.assertEqual(len(metas), 4)
        for meta in metas:
            self.assertEqual(meta["pixelFormat"], 875704438)

    def test_probe_baselines_include_gt_png_in_same_domain(self):
        baselines = ROOT / ".omp/research/restoration/restoration-b/task4-baselines/baselines.json"
        entries = json.loads(baselines.read_text())["entries"]

        self.assertTrue(entries)
        for entry in entries:
            self.assertTrue(Path(entry["gtPng"][0]).exists(), entry["id"])

    @unittest.skipUnless(LOCKED_DATASET.exists(), "locked dataset is not present")
    def test_locked_softened_dataset_has_zero_hash_overlap(self):
        manifest = json.loads(LOCKED_DATASET.read_text())

        for key in ("gt_sha256", "degraded_sha256"):
            train_hashes = {sha for pair in manifest["pairs"]
                            if pair["role"] == "train" for sha in pair[key]}
            validation_hashes = {sha for pair in manifest["pairs"]
                                 if pair["role"] == "validation" for sha in pair[key]}
            self.assertEqual(train_hashes & validation_hashes, set())

if __name__ == "__main__":
    unittest.main(verbosity=2)
