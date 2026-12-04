import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gate3 import candidate_passed  # noqa: E402


def good_arm(mode="zero"):
    return {
        "clampMode": mode,
        "ringingFrac": 0.004,
        "ringingMaxCodes": 7.0,
        "envelopeMaxCodes": 0.0005,
        "heldout": {
            "scene1-hud": {"overshootFractionMax": 0.004, "overshootMaxCodes": 3.0,
                           "edgeModelVsOff": 1.05},
            "scene2-saturated-ui": {"overshootFractionMax": 0.004, "overshootMaxCodes": 3.0,
                                    "edgeModelVsOff": 1.05},
            "scene3-dark": {"overshootFractionMax": 0.0, "overshootMaxCodes": 0.0,
                            "edgeModelVsOff": 1.05},
            "scene4-motion": {"overshootFractionMax": 0.004, "overshootMaxCodes": 3.0,
                              "edgeModelVsOff": 1.05, "temporalMadModelVsOff": 1.02},
        },
    }


class Gate3Tests(unittest.TestCase):
    def test_zero_mode_passes_with_float_tolerance(self):
        self.assertTrue(candidate_passed(good_arm()))

    def test_zero_mode_rejects_envelope_over_one_milli_code(self):
        arm = good_arm()
        arm["envelopeMaxCodes"] = 0.0011
        self.assertFalse(candidate_passed(arm))

    def test_nonzero_modes_allow_four_codes_but_not_more(self):
        arm = good_arm("gated")
        arm["envelopeMaxCodes"] = 4.0
        self.assertTrue(candidate_passed(arm))
        arm["envelopeMaxCodes"] = 4.1
        self.assertFalse(candidate_passed(arm))

    def test_ringing_hard_gates(self):
        arm = good_arm()
        arm["ringingFrac"] = 0.006
        self.assertFalse(candidate_passed(arm))
        arm = good_arm()
        arm["ringingMaxCodes"] = 9.0
        self.assertFalse(candidate_passed(arm))

    def test_heldout_dark_and_edge_gates(self):
        arm = good_arm()
        arm["heldout"]["scene3-dark"]["overshootFractionMax"] = 0.001
        self.assertFalse(candidate_passed(arm))
        arm = good_arm()
        arm["heldout"]["scene1-hud"]["edgeModelVsOff"] = 1.36
        self.assertFalse(candidate_passed(arm))
        arm = good_arm()
        arm["heldout"]["scene4-motion"]["temporalMadModelVsOff"] = 1.06
        self.assertFalse(candidate_passed(arm))


if __name__ == "__main__":
    unittest.main()
