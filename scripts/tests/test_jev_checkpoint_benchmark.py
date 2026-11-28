"""Offline coverage for benchmark shape and receipt provenance."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import jev_checkpoint_benchmark as benchmark
import jev_telemetry_pilot as pilot


class CheckpointBenchmarkTests(unittest.TestCase):
    def test_frozen_holdout_and_no_gold_in_requests(self):
        jobs, gold = benchmark.jobs_and_gold()
        self.assertEqual(len(jobs), 1024)
        self.assertEqual(len({j["id"] for j in jobs}), 1024)
        self.assertTrue(all(j["state"]["synthetic"] for j in jobs))
        self.assertTrue(all(set(j["state"]) == {"synthetic", "task", "admission_observations",
                                                "verification_observations"} for j in jobs))
        self.assertEqual(sum(a["split"] == "heldout" for a in gold.values()), 256)
        dev = {a["case"] for a in gold.values() if a["split"] == "development"}
        heldout = {a["case"] for a in gold.values() if a["split"] == "heldout"}
        self.assertFalse(dev & heldout)

    def test_rejects_duplicate_or_unbound_receipt(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "benchmark"
            benchmark.prepare(root)
            live = root / "live"
            live.mkdir()
            job = benchmark.jobs_and_gold()[0][0]
            receipt = {"id": job["id"], "model": job["model"], "request_sha256": "wrong",
                       "status": "error"}
            (live / "0001.receipt.json").write_text(json.dumps(receipt))
            with self.assertRaisesRegex(ValueError, "mismatched receipt"):
                benchmark.score(root)
            receipt["request_sha256"] = pilot.digest({k: job[k] for k in ("state", "questions", "model")})
            for name in ("0001", "0002"):
                (live / (name + ".receipt.json")).write_text(json.dumps(receipt))
            with self.assertRaisesRegex(ValueError, "duplicate"):
                benchmark.score(root)

    def test_pairs_by_frozen_input_and_refuses_partial_run(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "benchmark"
            jobs, gold = benchmark.jobs_and_gold()
            pair = [dict(jobs[i], id=f"opaque-{i}") for i in range(2)]
            selected = {row["id"]: gold[jobs[i]["id"]] for i, row in enumerate(pair)}
            with mock.patch.object(benchmark, "jobs_and_gold", return_value=(pair, selected)):
                benchmark.prepare(root)
            live = root / "live"
            live.mkdir()
            for i, job in enumerate(pair):
                receipt = {"id": job["id"], "model": job["model"], "status": "ok",
                           "request_sha256": pilot.digest({k: job[k] for k in ("state", "questions", "model")}),
                           "answers": {"resume_supported": {"choice": "yes" if i == 0 else "no"},
                                       "current_result": {"choice": "pass"}}}
                (live / f"{i:04}.receipt.json").write_text(json.dumps(receipt))
                if i == 0:
                    with self.assertRaisesRegex(ValueError, "incomplete run"):
                        benchmark.score(root)
            benchmark.score(root)
            score = json.loads((root / "evaluation/score.json").read_text())
            self.assertEqual(score["paired_answers"], 2)
            self.assertEqual(score["paired_disagreements"], 1)
            self.assertEqual(score["failures"], {})


if __name__ == "__main__":
    unittest.main()
