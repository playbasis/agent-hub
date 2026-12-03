"""End-to-end offline tests on invented data. No real human sessions."""

import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest


SPEC = importlib.util.spec_from_file_location("comparison_trial", Path(__file__).resolve().parents[1] / "project_memory_trial.py")
trial = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trial)


class TrialComparisonTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.results = self.root / "attempts"
        self.results.mkdir(mode=0o700)
        self.manifest = self.root / "frozen.json"
        inputs = []
        for kind in ("binary", "rubric", "activity", "profile", "brief", "evidence"):
            path = self.root / kind
            path.write_text(kind if kind != "brief" else "evidence")
            item = {"id": kind, "kind": kind, "path": str(path)}
            if kind == "evidence":
                item.update(scope="local", basis="observation", effective_on="2026-11-01", available_at="2026-11-01T00:00:00Z")
            inputs.append(item)
        arms = {"overview": ["activity", "profile"], "briefs": ["brief"]}
        cps = [{"id": key, "exercise": "partner", "as_of": f"2026-11-{day}T12:00:00Z",
                "arms": arms, "evidence": ["evidence"]} for day, key in (("26", "early"), ("28", "late"))]
        rubric = {"schema": "project-memory-trial-rubric/1", "assignments": {"p01": {"partner": "overview"},
                 "p02": {"partner": "briefs"}}, "criteria": {c["id"]: {k: {"standard": "Frozen test criterion",
                 "sources": ["evidence"]} for k in trial.TASKS["partner"]} for c in cps}}
        (self.root / "rubric").write_bytes(trial.encoded(rubric))
        spec = self.root / "study.json"
        spec.write_bytes(trial.encoded({"schema": trial.SPEC, "fixture": "synthetic", "timezone": "UTC",
                                         "files": inputs, "checkpoints": cps}))
        self.digest = trial.freeze(spec, self.manifest)

    def record(self, person, cp, prior=None, kind="rehearsal", filename=None):
        # Only tests use a mock terminal. Never write these to operator directories.
        class SyntheticTerminal(io.StringIO):
            def isatty(self):
                return True
        path = self.results / (filename or (person + "-" + cp + ".jsonl"))
        args = SimpleNamespace(manifest=self.manifest, manifest_sha256=self.digest, output=path, checkpoint=cp,
                               participant=person, facilitator="fac01", kind=kind, cold_start=True, unfamiliar=True,
                               arm="overview" if person == "p01" else "briefs", preregistered=True, previous_attempt=prior)
        events = ["", "click ci evidence", "verify ci yes"] + ["met " + k + " ci" for k in trial.TASKS["partner"]]
        trial.record(args, SyntheticTerminal("\n".join(events + ["counts 0 1", "finish completed", ""])),
                     iter(range(0, 20_000_000, 1_000_000)).__next__)
        return path

    def report(self):
        return trial.compare(self.manifest, self.digest, self.results)

    def test_rehearsals_do_not_create_human_results_or_expose_roles(self):
        self.assertEqual(self.report()["receipt_count"], 0)
        a = self.record("p01", "early")
        self.record("p01", "late", a)
        result = self.report()
        self.assertEqual(result["schema"], "project-memory-trial-comparison/1")
        self.assertEqual(result["receipt_kinds"], {"rehearsal": 2, "uncoached-human": 0, "model-assisted": 0})
        self.assertEqual(result["contrasts"], [])
        self.assertTrue(all(cell["observed"] == 0 for cp in result["checkpoints"] for cell in cp["arms"]))
        for marker in ["p01", "fac01", str(self.root)]:
            self.assertNotIn(marker, json.dumps(result))

    def test_record_blocks_skipped_wrong_kind_or_wrong_person_before_opening_log(self):
        with self.assertRaises(trial.InvalidTrial):
            self.record("p02", "late")
        first = self.record("p01", "early")
        with self.assertRaises(trial.InvalidTrial):
            self.record("p02", "late", first)
        with self.assertRaises(trial.InvalidTrial):
            self.record("p01", "late", first, kind="uncoached-human")
        self.assertEqual(len(list(self.results.iterdir())), 1)

    def test_complete_synthetic_records_compare_but_do_not_certify_an_effect(self):
        for person in ("p01", "p02"):
            first = self.record(person, "early", kind="uncoached-human")
            self.record(person, "late", first, kind="uncoached-human")
        # Reporting old measurements does not depend on today's app binary.
        (self.root / "binary").write_text("a different build")
        self.assertEqual(len(self.report()["contrasts"]), 2)
        late = self.results / "p01-late.jsonl"
        lines = late.read_bytes().splitlines(keepends=True)
        header = json.loads(lines[0])
        header.pop("previous_attempt_sha256")
        late.write_bytes(trial.encoded(header) + b"".join(lines[1:]))
        result = self.report()
        self.assertEqual(result["contrasts"], [], "Unordered later exposure may also contaminate the early answer.")
        self.assertEqual(result["receipt_kinds"]["uncoached-human"], 4)

    def test_private_ledger_and_unchanged_scoring_input_required(self):
        original = self.record("p01", "early")
        alias = self.results / "copy.jsonl"
        alias.symlink_to(original)
        with self.assertRaises(trial.InvalidTrial):
            self.report()
        alias.unlink()
        os.chmod(self.results, 0o755)
        with self.assertRaises(trial.InvalidTrial):
            self.report()
        os.chmod(self.results, 0o700)
        (self.root / "rubric").write_text("altered")
        with self.assertRaises(trial.InvalidTrial):
            self.report()


if __name__ == "__main__":
    unittest.main()
