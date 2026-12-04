import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gate2 import build_report, candidate_passed  # noqa: E402


class Gate2Tests(unittest.TestCase):
    def test_candidate_requires_convergence_gates_and_edge_gain(self):
        summary = {
            "bestEpoch": 4,
            "history": [{"valPsnrNorm": 10.0}, {"valPsnrNorm": 10.002}],
        }
        heldout = {
            "gates": {"all": True},
            "clips": {
                "a": {"edgeModelVsOff": 1.02},
                "b": {"edgeModelVsOff": 1.015},
            },
        }

        self.assertTrue(candidate_passed(summary, heldout))
        self.assertFalse(candidate_passed({**summary, "bestEpoch": 2}, heldout))
        self.assertFalse(candidate_passed({
            **summary, "history": [{"valPsnrNorm": 10.0}, {"valPsnrNorm": 10.0005}]}, heldout))
        self.assertFalse(candidate_passed(summary, {
            **heldout, "gates": {"all": False}}))
        self.assertFalse(candidate_passed(summary, {
            **heldout, "clips": {"a": {"edgeModelVsOff": 0.99},
                                 "b": {"edgeModelVsOff": 1.015}}}))

    def test_build_report_reads_history_from_metrics_json(self):
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory) / "run"
            run.mkdir()
            (run / "weights.pt").write_bytes(b"weights")
            (run / "summary.json").write_text(json.dumps({"bestEpoch": 4}))
            (run / "metrics.json").write_text(json.dumps({
                "config": {"arch": "base5", "loss": "l1_highfreq", "gradient_weight": 1.0},
                "history": [{"valPsnrNorm": 10.0}, {"valPsnrNorm": 10.002}]}))
            (run / "heldout.json").write_text(json.dumps({
                "weights": str(run / "weights.pt"), "checkpointArch": "base5",
                "gates": {"all": True},
                "clips": {"a": {"edgeModelVsOff": 1.02}}}))

            report = build_report(directory)

            self.assertAlmostEqual(report["rows"][0]["valGain"], 0.002, places=6)
            self.assertEqual(report["rows"][0]["arch"], "base5")
            self.assertEqual(report["rows"][0]["gradientWeight"], 1.0)
            self.assertTrue(report["rows"][0]["passed"])

    def test_gain_uses_best_checkpoint_when_final_epoch_regresses(self):
        summary = {
            "bestEpoch": 4,
            "bestValPsnrNorm": 11.0,
            "history": [{"valPsnrNorm": 10.0}, {"valPsnrNorm": 9.9}],
        }
        heldout = {
            "gates": {"all": True},
            "clips": {"a": {"edgeModelVsOff": 1.02}},
        }

        self.assertTrue(candidate_passed(summary, heldout))

    def test_build_report_rejects_heldout_from_another_checkpoint(self):
        with tempfile.TemporaryDirectory() as directory:
            run = Path(directory) / "run"
            run.mkdir()
            (run / "weights.pt").write_bytes(b"weights")
            (run / "summary.json").write_text(json.dumps({"bestEpoch": 4}))
            (run / "metrics.json").write_text(json.dumps({
                "config": {"arch": "base", "gradient_weight": 1.0},
                "history": [{"valPsnrNorm": 10.0}, {"valPsnrNorm": 10.002}]}))
            (run / "heldout.json").write_text(json.dumps({
                "weights": "other/weights.pt", "checkpointArch": "base",
                "gates": {"all": True},
                "clips": {"a": {"edgeModelVsOff": 1.02}}}))

            report = build_report(directory)

            self.assertFalse(report["rows"][0]["provenanceOk"])
            self.assertFalse(report["rows"][0]["passed"])


if __name__ == "__main__":
    unittest.main()
