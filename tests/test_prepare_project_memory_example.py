import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


class ExampleHandoverTest(unittest.TestCase):
    def test_generator_pins_fictional_document_and_never_overwrites(self):
        script = Path(__file__).resolve().parents[1] / "scripts" / "prepare-project-memory-example.py"
        spec = importlib.util.spec_from_file_location("example", script)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "example"
            profiles, project = module.prepare(root)
            profile = json.loads((Path(profiles) / "field-notes.json").read_text())
            handover = profile["handover"]
            document = Path(handover["documentPath"])
            self.assertTrue(document.is_relative_to(Path(project)))
            self.assertEqual(hashlib.sha256(document.read_bytes()).hexdigest(), handover["documentSHA256"])
            self.assertIn("Fictional", document.read_text())
            record = handover["resumption"]
            for ref in (record["authoritySource"], record["runbook"]):
                path = Path(ref["path"])
                self.assertEqual(path.parent, Path(project))
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), ref["sha256"])
                self.assertIn(ref["section"], path.read_text())
            self.assertEqual(profile["milestones"][0]["source"]["path"], str(document))
            with self.assertRaises(FileExistsError):
                module.prepare(root)


if __name__ == "__main__":
    unittest.main()
