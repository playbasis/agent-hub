import hashlib
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


trial = load("project_memory_trial")
reader = load("trial_result_reader")
MANIFEST = "a" * 64
CHECKPOINTS = {"c1": {"exercise": "production", "evidence": ["source"],
                      "arms": {"overview": [], "briefs": []}}}


class ReaderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = os.path.join(self.temp.name, "receipt.jsonl")
        self.header = {"schema": trial.LOG, "manifest_sha256": MANIFEST, "kind": "rehearsal",
                       "arm": "overview", "checkpoint": "c1", "participant": "p1",
                       "facilitator": "f1", "cold_start_attested": True,
                       "unfamiliar_attested": True, "preregistered_pair": False}

    def read(self, rows, mode=0o600):
        raw = b"".join(trial.encoded(row) for row in rows)
        with open(self.path, "wb") as stream:
            stream.write(raw)
        os.chmod(self.path, mode)
        return reader.read_attempt(trial, self.path, MANIFEST, CHECKPOINTS, lambda *args: {})

    def finished(self):
        attempt = trial.Attempt(CHECKPOINTS["c1"])
        event = {"event": "finish", "outcome": "completed"}
        attempt.apply(event, 5)
        summary = {"event": "summary", "kind": "rehearsal", "arm": "overview", "checkpoint": "c1",
                   "preregistered_pair": False, **attempt.summary("completed")}
        return [self.header, {"elapsed_ms": 5, **event}, summary]

    def test_finished_replayed_and_chained(self):
        rows = self.finished()
        rows[0]["previous_attempt_sha256"] = "b" * 64
        result = self.read(rows)
        self.assertTrue(result["complete_log"])
        self.assertEqual(result["outcome"], "completed")
        self.assertEqual(result["previous_attempt_sha256"], "b" * 64)
        self.assertEqual(result["digest"], hashlib.sha256(b"".join(trial.encoded(r) for r in rows)).hexdigest())

    def test_prefixes_are_interrupted(self):
        for rows in ([self.header], self.finished()[:2]):
            result = self.read(rows)
            self.assertFalse(result["complete_log"])
            self.assertEqual(result["outcome"], "interrupted")
        rows = self.finished()
        rows.pop(1)
        rows[1]["outcome"] = "stopped"
        self.assertEqual(self.read(rows)["outcome"], "interrupted")

    def test_tamper_and_terminal_order_rejected(self):
        rows = self.finished()
        rows[2]["criteria_recorded"] = False
        with self.assertRaises(trial.InvalidTrial):
            self.read(rows)
        rows = self.finished()
        with self.assertRaises(trial.InvalidTrial):
            self.read(rows + [rows[-1]])
        with self.assertRaises(trial.InvalidTrial):
            self.read(rows[:2] + [{"event": "counts", "elapsed_ms": 6, "unsupported": 0, "irrelevant": 0}])

    def test_legacy_is_not_comparative(self):
        rows = self.finished()
        del rows[0]["preregistered_pair"]
        del rows[2]["preregistered_pair"]
        del rows[2]["facilitator_relevant_click_ms"]
        result = self.read(rows)
        self.assertTrue(result["complete_log"])
        self.assertFalse(result["strict"])

    def test_bad_scope_permissions_and_time(self):
        rows = self.finished()
        rows[0]["manifest_sha256"] = "b" * 64
        with self.assertRaises(trial.InvalidTrial):
            self.read(rows)
        rows = self.finished()
        rows[1]["elapsed_ms"] = True
        with self.assertRaises(trial.InvalidTrial):
            self.read(rows)
        with self.assertRaises(trial.InvalidTrial):
            self.read(self.finished(), mode=0o644)

    def test_notes_are_not_returned(self):
        rows = self.finished()
        rows.insert(1, {"event": "task", "id": "authority_premise", "result": "missed",
                        "citation": None, "note": "redacted observation", "elapsed_ms": 1})
        attempt = trial.Attempt(CHECKPOINTS["c1"])
        attempt.apply({k: v for k, v in rows[1].items() if k != "elapsed_ms"}, 1)
        attempt.apply({"event": "finish", "outcome": "completed"}, 5)
        rows[-1].update(attempt.summary("completed"))
        self.assertNotIn("redacted observation", repr(self.read(rows)))

    def test_strict_policy_is_replayed_and_legacy_diagnostic_downgrades(self):
        self.header["preregistered_pair"] = True
        policy = {key: set() for key in trial.TASKS["production"]}
        policy["authority_premise"] = {"source"}
        events = [
            {"event": "click", "id": "x", "source": "source"},
            {"event": "verify", "click": "x", "relevant": True},
            {"event": "task", "id": "authority_premise", "result": "met", "citation": "x", "note": ""},
            {"event": "finish", "outcome": "completed"},
        ]
        attempt = trial.Attempt(CHECKPOINTS["c1"], policy)
        for ms, event in enumerate(events, 1):
            attempt.apply(event, ms)
        summary = {"event": "summary", "kind": "rehearsal", "arm": "overview", "checkpoint": "c1",
                   "preregistered_pair": True, **attempt.summary("completed")}
        rows = [self.header] + [{"elapsed_ms": ms, **event} for ms, event in enumerate(events, 1)] + [summary]
        with open(self.path, "wb") as stream:
            stream.write(b"".join(trial.encoded(row) for row in rows))
        os.chmod(self.path, 0o600)
        result = reader.read_attempt(trial, self.path, MANIFEST, CHECKPOINTS, lambda *args: policy)
        self.assertTrue(result["strict"])
        self.assertEqual(result["summary"]["verified_citation_ms"], 1)
        del summary["facilitator_relevant_click_ms"]
        with open(self.path, "wb") as stream:
            stream.write(b"".join(trial.encoded(row) for row in rows))
        result = reader.read_attempt(trial, self.path, MANIFEST, CHECKPOINTS, lambda *args: policy)
        self.assertFalse(result["strict"])
        policy["authority_premise"] = {"other"}
        with self.assertRaises(trial.InvalidTrial):
            reader.read_attempt(trial, self.path, MANIFEST, CHECKPOINTS, lambda *args: policy)


if __name__ == "__main__":
    unittest.main()
