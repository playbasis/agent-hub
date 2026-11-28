"""Offline checks for the frozen Hub telemetry experiment."""
import sys
import tempfile
import unittest
from collections import Counter
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import jev_hub_benchmark as benchmark
import jev_telemetry_pilot as pilot


class HubBenchmarkTests(unittest.TestCase):
    def test_factorial_coverage_and_holdout_are_frozen_per_pair(self):
        jobs, gold = benchmark.jobs_and_gold()
        self.assertEqual(len(jobs), 1024)
        self.assertEqual(len(gold), 1024)
        self.assertEqual(len({pilot.digest(job["state"]) for job in jobs}), 512)
        self.assertEqual(Counter(row["split"] for row in gold.values()), {"development": 768, "holdout": 256})
        for a, b in zip(jobs[::2], jobs[1::2]):
            self.assertEqual(a["state"], b["state"])
            self.assertEqual(a["questions"], b["questions"])
            self.assertEqual(gold[a["id"]], gold[b["id"]])
            self.assertEqual(set(a["state"]), {"synthetic", "scenario", "observations"})
            self.assertEqual(set(a), {"id", "model", "state", "questions"})
            self.assertIn(gold[a["id"]]["answer"], a["questions"]["assessment"]["criteria"])

    def test_native_cohort_drops_private_fields_and_tracks_missing_vs_zero(self):
        def evidence(provider, suffix, tool_count, counts):
            return {"evidenceID": "PRIVATE-EVIDENCE-" + suffix, "sessionID": "PRIVATE-SESSION-" + suffix,
                    "turnID": "PRIVATE-TURN", "text": "PRIVATE-PROMPT",
                    "metadata": {"provider": provider, "toolCount": tool_count, "historyPartial": True,
                                 "categoryCounts": {**counts, "PRIVATE-CATEGORY": 99}, "models": ["PRIVATE-MODEL"]}}
        claude = evidence("claude", "a", None, {"Research": 3, "Tests": 3})
        codex = evidence("codex", "b", 0, {"Review": 2})
        jobs, gold, composition = benchmark.native_jobs([claude, codex], per_provider=1)
        self.assertNotIn(b"PRIVATE", pilot.canonical(jobs))
        self.assertEqual([job["state"]["recorded_tool_count"] for job in jobs], [None, 0])
        self.assertEqual([gold[job["id"]]["answers"] for job in jobs],
                         [{"work_mix": "unknown", "coverage": "unmeasured"},
                          {"work_mix": "review", "coverage": "recorded_zero"}])
        self.assertEqual(composition["claude"], {"turns": 1, "sessions": 1, "partial_turns": 1})
        with self.assertRaisesRegex(ValueError, "not enough uniquely bound"):
            benchmark.native_jobs([claude, claude, codex], per_provider=1)

    def test_score_requires_complete_bound_receipts_and_counts_disagreements(self):
        jobs, gold = benchmark.jobs_and_gold()
        jobs = jobs[:2]
        gold = {j["id"]: gold[j["id"]] for j in jobs}
        with tempfile.TemporaryDirectory() as base:
            root = Path(base)
            with mock.patch.object(benchmark, "jobs_and_gold", return_value=(jobs, gold)):
                benchmark.prepare(root / "frozen")
            live = root / "live"
            live.mkdir()
            for index, job in enumerate(jobs):
                receipt = {"id": job["id"], "model": job["model"], "status": "ok",
                           "request_sha256": pilot.digest({k: job[k] for k in ("model", "state", "questions")}),
                           "answers": {"assessment": {"choice": "observed" if index else "unverified"}}}
                path = live / f"{index}.receipt.json"
                path.write_bytes(pilot.canonical(receipt))
                if not index:
                    with self.assertRaisesRegex(ValueError, "incomplete run"):
                        benchmark.score(root / "frozen", [live], root / "incomplete")
            benchmark.score(root / "frozen", [live], root / "score")
            results = pilot.strict_json((root / "score/score.json").read_bytes())
            self.assertEqual((results["attempts"], results["paired"], results["disagreed"]), (2, 1, 1))
            self.assertEqual(sum(r["unsupported_positive"] for r in results["rows"].values()), 1)
            receipt["request_sha256"] = "bad"
            path.write_bytes(pilot.canonical(receipt))
            with self.assertRaisesRegex(ValueError, "mismatched receipt"):
                benchmark.score(root / "frozen", [live], root / "tampered")
