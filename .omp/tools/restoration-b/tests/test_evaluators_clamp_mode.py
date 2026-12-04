import sys
import unittest
from pathlib import Path

import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from evaluate_checkpoints import build_model as build_checkpoint_model  # noqa: E402
from evaluate_heldout import build_model as build_heldout_model  # noqa: E402
from train import ResidualCNN  # noqa: E402


class EvaluatorClampModeTests(unittest.TestCase):
    def test_evaluators_restore_checkpoint_clamp_mode(self):
        source = ResidualCNN("base5")
        checkpoint = {
            "arch": "base5", "clampMode": "gated",
            "state_dict": {key: value.clone() for key, value in source.state_dict().items()},
        }

        self.assertEqual(build_checkpoint_model(checkpoint, "cpu").clamp_mode, "gated")
        self.assertEqual(build_heldout_model(checkpoint, "cpu").clamp_mode, "gated")


if __name__ == "__main__":
    unittest.main()
