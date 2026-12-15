import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "token-history-import-add-models.py"
IMPORT = {"schema": "token-history-import/1", "source": "Test",
          "series": [{"id": "azure-openai", "label": "Azure", "days": {"2026-03-01": 100, "2026-03-02": 50}}]}


class AddModelsTests(unittest.TestCase):
    def run_script(self, split, imported=IMPORT, extra=()):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            (folder / "import.json").write_text(json.dumps(imported))
            (folder / "split.json").write_text(json.dumps(split))
            result = subprocess.run([sys.executable, "-BI", str(SCRIPT), str(folder / "import.json"), str(folder / "split.json"),
                                     "--out", str(folder / "out.json"), *extra], capture_output=True, text=True)
            written = json.loads((folder / "out.json").read_text()) if (folder / "out.json").exists() else None
            return result, written

    def test_a_split_is_added_and_no_total_moves(self):
        result, out = self.run_script({"azure-openai": {"2026-03-01": {"GPT-5.5": 60, "GPT-5.4": 40, "GPT Image": 0}}})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(out["series"][0]["days"], IMPORT["series"][0]["days"])
        self.assertEqual(out["series"][0]["models"], {"2026-03-01": {"GPT-5.5": 60, "GPT-5.4": 40}})

    def test_bad_splits_are_refused_and_nothing_is_written(self):
        for split in ({"azure-openai": {"2026-03-01": {"GPT-5.5": 101}}},
                      {"azure-openai": {"2026-03-09": {"GPT-5.5": 1}}},
                      {"codex": {"2026-03-01": {"GPT-5.5": 1}}},
                      {"azure-openai": {"2026-03-01": {"GPT-5.5": 1.5}}},
                      {"azure-openai": {"2026-03-01": {"GPT-5.5": True}}},
                      {"azure-openai": {"2026-03-01": {" GPT-5.5": 1}}},
                      {"azure-openai": {"2026-03-01": {"": 1}}}):
            result, out = self.run_script(split)
            self.assertNotEqual(result.returncode, 0, split)
            self.assertIsNone(out, split)

    def test_an_existing_split_is_only_replaced_when_asked(self):
        imported = json.loads(json.dumps(IMPORT))
        imported["series"][0]["models"] = {"2026-03-02": {"GPT-5": 50}}
        split = {"azure-openai": {"2026-03-01": {"GPT-5.5": 10}}}
        self.assertNotEqual(self.run_script(split, imported)[0].returncode, 0)
        result, out = self.run_script(split, imported, ("--replace",))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(out["series"][0]["models"], {"2026-03-01": {"GPT-5.5": 10}})


if __name__ == "__main__":
    unittest.main()
