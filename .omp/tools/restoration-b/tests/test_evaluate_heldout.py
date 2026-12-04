import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from evaluate_heldout import heldout_clip_dir, load_manifest  # noqa: E402


class EvaluateHeldoutTests(unittest.TestCase):
    def test_custom_dataset_root_is_used(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = {"pairs": []}
            (root / "dataset.json").write_text(json.dumps(manifest))

            self.assertEqual(load_manifest(root), manifest)
            self.assertEqual(heldout_clip_dir(root, "scene1-hud"),
                             root / "heldout" / "scene1-hud")


if __name__ == "__main__":
    unittest.main()
