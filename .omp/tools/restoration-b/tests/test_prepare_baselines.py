import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from prepare_baselines import CHROMA_BYTES, write_combined_fixture  # noqa: E402


class PrepareBaselinesTests(unittest.TestCase):
    def test_fixture_uses_manifest_root_not_module_default(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "degraded.y"
            source.write_bytes(bytes(range(256)) * (1920 * 1080 // 256))
            pair = {"id": "p", "frames": 1, "degraded": ["degraded.y"]}
            fixture = root / "fixture"

            write_combined_fixture([pair], "degraded", fixture, 1, root)

            self.assertEqual((fixture / "frame-000.bin").read_bytes(),
                             source.read_bytes() + bytes([128]) * CHROMA_BYTES)


if __name__ == "__main__":
    unittest.main()
