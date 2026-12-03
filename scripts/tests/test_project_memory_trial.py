import importlib.util
import io
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "project_memory_trial.py"
SPEC = importlib.util.spec_from_file_location("project_memory_trial", SCRIPT)
trial = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trial)


class ProjectMemoryTrialTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        entries = []
        for key, kind in (("app", "binary"), ("rubric", "rubric"), ("brief", "brief"),
                          ("profile", "profile"), ("activity", "activity"), ("source", "evidence")):
            path = self.root / key
            path.write_text(f"synthetic {key}\n")
            item = {"id": key, "kind": kind, "path": str(path)}
            if kind == "evidence":
                item.update(basis="observation", effective_on="2026-11-21", available_at="2026-11-28T19:01:00+07:00",
                            scope="production")
            entries.append(item)
        self.first_visit = {"id": "cold-start", "exercise": "first-visit", "as_of": "2026-11-29T08:00:00+07:00",
                            "evidence": ["source"], "arms": {"overview": ["profile", "activity"]}}
        self.spec = {"schema": trial.SPEC, "fixture": "synthetic", "timezone": "Asia/Bangkok",
                     "files": entries, "checkpoints": [self.first_visit]}
        self.spec_path = self.root / "spec.json"
        self.manifest = self.root / "manifest.json"
        self.log = self.root / "attempt.jsonl"

    def freeze(self):
        self.spec_path.write_bytes(trial.encoded(self.spec))
        return trial.freeze(self.spec_path, self.manifest)

    def args(self, manifest_id, **updates):
        result = dict(manifest=self.manifest, manifest_sha256=manifest_id, output=self.log, arm="overview", kind="rehearsal",
                      checkpoint="cold-start", participant="anonymous-one", facilitator="facilitator-one",
                      cold_start=True, unfamiliar=True)
        return SimpleNamespace(**(result | updates))

    def test_frozen_inputs_allow_prior_plan_but_not_future_knowledge_or_observation(self):
        self.first_visit["as_of"] = "2026-11-28T19:00:00+07:00"
        with self.assertRaisesRegex(trial.InvalidTrial, "future"):
            self.freeze()
        self.assertFalse(self.manifest.exists())
        self.first_visit["as_of"] = "2026-11-28T19:01:00+07:00"
        self.spec["files"][-1]["effective_on"] = "2026-12-01"
        with self.assertRaisesRegex(trial.InvalidTrial, "future observation"):
            self.freeze()
        self.spec["files"][-1]["basis"] = "plan"
        self.assertEqual(len(self.freeze()), 64)

    def test_paired_arms_must_exist_and_cannot_include_rubric(self):
        self.first_visit["exercise"] = "production"
        with self.assertRaisesRegex(trial.InvalidTrial, "arms"):
            self.freeze()
        self.first_visit["arms"]["briefs"] = ["rubric"]
        with self.assertRaisesRegex(trial.InvalidTrial, "dated documents"):
            self.freeze()
        self.first_visit["arms"]["briefs"] = ["brief"]
        self.freeze()

    def test_pins_no_replacement_or_symlink_and_manifest_is_private(self):
        frozen_id = self.freeze()
        self.assertEqual(self.manifest.stat().st_mode & 0o777, 0o600)
        with self.assertRaises(FileExistsError):
            self.freeze()
        digest, inputs, checkpoints = trial.frozen(self.manifest)
        self.assertEqual(digest, frozen_id)
        self.assertIn("cold-start", checkpoints)
        trial.check_inputs(inputs)
        app = self.root / "app"
        app.unlink()
        app.symlink_to(self.root / "brief")
        with self.assertRaisesRegex(trial.InvalidTrial, "app: pinned input unavailable"):
            trial.check_inputs(inputs)
        self.manifest.chmod(0o644)
        with self.assertRaisesRegex(trial.InvalidTrial, "private"):
            trial.frozen(self.manifest)

    def test_wrong_click_is_not_evidence_and_unknown_time_is_not_zero(self):
        attempt = trial.Attempt(self.first_visit)
        attempt.apply({"event": "click", "id": "wrong", "source": None}, 3_000)
        with self.assertRaises(trial.InvalidTrial):
            attempt.apply({"event": "verify", "click": "wrong", "relevant": True}, 4_000)
        attempt.apply({"event": "verify", "click": "wrong", "relevant": False}, 4_000)
        with self.assertRaises(trial.InvalidTrial):
            attempt.apply({"event": "click", "id": "future", "source": "future-receipt"}, 5_000)
        attempt.apply({"event": "task", "id": "usable_now", "result": "missed", "citation": None, "note": ""}, 20_000)
        attempt.apply({"event": "task", "id": "next_check", "result": "met", "citation": None, "note": ""}, 31_000)
        with self.assertRaisesRegex(trial.InvalidTrial, "citation"):
            attempt.apply({"event": "task", "id": "opened_unresolved_evidence", "result": "met", "citation": "wrong", "note": ""}, 52_000)
        attempt.apply({"event": "click", "id": "right", "source": "source"}, 88_000)
        attempt.apply({"event": "verify", "click": "right", "relevant": True}, 91_000)
        attempt.apply({"event": "task", "id": "opened_unresolved_evidence", "result": "met", "citation": "right", "note": ""}, 92_000)
        report = attempt.summary("timeout")
        self.assertEqual(report["verified_citation_ms"], 88_000)
        self.assertTrue(report["criteria"]["opened_unresolved_evidence"]["by_deadline"])
        self.assertFalse(report["criteria"]["next_check"]["by_deadline"])
        self.assertFalse(report["criteria"]["usable_now"]["by_deadline"])
        self.assertIsNone(report["criteria"]["production_build"]["elapsed_ms"])

    def test_interactive_human_gate_and_rehearsal_label(self):
        manifest_id = self.freeze()
        with self.assertRaisesRegex(trial.InvalidTrial, "interactive"):
            trial.record(self.args(manifest_id, kind="uncoached-human"), io.StringIO("\n"))
        with self.assertRaisesRegex(trial.InvalidTrial, "frozen fingerprint"):
            trial.record(self.args("0" * 64), io.StringIO("\n"))
        self.assertFalse(self.log.exists())
        report = trial.record(self.args(manifest_id), io.StringIO('\n{"event":"finish","outcome":"timeout"}\n'),
                              iter((0, 99_000_000_000)).__next__)
        rows = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(rows[0]["kind"], "rehearsal")
        self.assertEqual(rows[0]["manifest_sha256"], manifest_id)
        self.assertEqual(rows[1]["elapsed_ms"], 99_000)
        self.assertEqual(report["kind"], "rehearsal")
        self.assertEqual(rows[-1]["kind"], "rehearsal")
        self.assertEqual(report["outcome"], "timeout")
        self.assertEqual(report["criteria_recorded"], 0)
        self.assertIsNone(report["verified_citation_ms"])
        self.assertEqual(self.log.stat().st_mode & 0o777, 0o600)

    def test_input_change_during_attempt_leaves_unsealed_log(self):
        manifest_id = self.freeze()
        calls = []
        def clock():
            calls.append(True)
            if len(calls) == 2:
                (self.root / "app").write_text("another build")
            return len(calls) * 1_000_000
        with self.assertRaisesRegex(trial.InvalidTrial, "app: pinned input changed"):
            trial.record(self.args(manifest_id), io.StringIO('\n{"event":"finish","outcome":"completed"}\n'), clock)
        self.assertNotIn('"event":"summary"', self.log.read_text())

    def test_short_commands_use_the_same_relevance_and_timing_rules(self):
        manifest_id = self.freeze()
        events = io.StringIO("\nclick wrong -\nverify wrong no\nclick relevant source\nverify relevant yes\n"
                             "met opened_unresolved_evidence relevant\nunobserved monday_choice\ncounts 0 -\nfinish timeout\n")
        clock = iter(i * 1_000_000 for i in range(9)).__next__
        report = trial.record(self.args(manifest_id), events, clock)
        self.assertEqual(report["verified_citation_ms"], 3)
        self.assertEqual(report["criteria"]["opened_unresolved_evidence"]["elapsed_ms"], 3)
        self.assertIsNone(report["criteria"]["monday_choice"]["elapsed_ms"])
        self.assertEqual(report["counts"], {"unsupported": 0, "irrelevant": None})

    def test_bad_interactive_input_does_not_end_the_attempt(self):
        class ObserverTerminal(io.StringIO):
            def isatty(self):
                return True

        manifest_id = self.freeze()
        report = trial.record(self.args(manifest_id), ObserverTerminal("\n{bad json\nfinish stopped\n"),
                              iter((0, 1_000_000, 2_000_000)).__next__)
        self.assertEqual(report["outcome"], "stopped")
        self.assertEqual(len(self.log.read_text().splitlines()), 3)

    def test_native_input_shares_only_admitted_evidence_at_cutoff(self):
        self.first_visit["exercise"] = "partner"
        self.first_visit["arms"]["briefs"] = ["brief"]
        future = self.root / "later"
        future.write_text("later receipt")
        self.spec["files"].append({"id": "later", "kind": "evidence", "path": str(future),
                                   "basis": "observation", "effective_on": "2026-12-01",
                                   "available_at": "2026-12-01T10:00:00+07:00", "scope": "production"})
        manifest_id = self.freeze()
        profiles = self.root / "profiles"
        profiles.mkdir()
        output = profiles / "overview.json"
        with self.assertRaisesRegex(trial.InvalidTrial, "expected fingerprint"):
            trial.overview_input(self.manifest, "0" * 64, "cold-start", output)
        with self.assertRaisesRegex(trial.InvalidTrial, "outside the single-profile"):
            trial.overview_input(self.manifest, manifest_id, "cold-start", self.root / "bad.json")
        trial.overview_input(self.manifest, manifest_id, "cold-start", output)
        native = json.loads(output.read_text())
        self.assertEqual(native["schema"], trial.OVERVIEW_INPUT)
        self.assertEqual(native["cutoff"], self.first_visit["as_of"])
        self.assertEqual([x["path"] for x in native["sources"]], [str(self.root / "source")])
        self.assertNotIn("brief", native)
        self.assertNotIn("register", native)

    def test_summary_only_baseline_cannot_start_a_paired_human_attempt(self):
        self.first_visit.update(exercise="partner", arms={"overview": ["profile", "activity"], "briefs": ["brief"]})
        manifest_id = self.freeze()
        with self.assertRaisesRegex(trial.InvalidTrial, "Original-document baseline rejected"):
            trial.audit_briefs(self.manifest, manifest_id, "cold-start")
        class Terminal(io.StringIO):
            def isatty(self):
                return True
        for arm in ("overview", "briefs"):
            with self.assertRaisesRegex(trial.InvalidTrial, "baseline rejected"):
                trial.record(self.args(manifest_id, kind="uncoached-human", arm=arm), Terminal("\n"))
            self.assertFalse(self.log.exists())

    def test_original_documents_assignment_and_criterion_specific_citation(self):
        self.first_visit.update(exercise="partner", evidence=["source", "other"],
                                arms={"overview": ["profile", "activity"], "briefs": ["b2", "brief"]})
        (self.root / "brief").write_bytes((self.root / "source").read_bytes())
        self.spec["files"].extend([
            {**self.spec["files"][-1], "id": "other", "path": str(self.root / "second-source")},
            {"id": "b2", "kind": "brief", "path": str(self.root / "second-source")},
        ])
        (self.root / "second-source").write_text("other synthetic evidence")
        rubric = {"schema": "project-memory-trial-rubric/1", "assignments": {"anonymous-one": {"partner": "briefs"}},
                  "criteria": {"cold-start": {key: {"standard": "Describe the limit", "sources": ["source"]}
                                              for key in trial.TASKS["partner"]}}}
        (self.root / "rubric").write_bytes(trial.encoded(rubric))
        manifest_id = self.freeze()
        chain = trial.audit_briefs(self.manifest, manifest_id, "cold-start")
        self.assertEqual([d["evidence_id"] for d in chain["documents"]], ["other", "source"])
        packet = self.root / "packet.zip"
        trial.briefs_packet(self.manifest, manifest_id, "cold-start", packet)
        with trial.zipfile.ZipFile(packet) as archive:
            self.assertEqual(archive.namelist(), ["document-01.txt", "document-02.txt", "index.json"])
            self.assertEqual(archive.read("document-01.txt"), (self.root / "second-source").read_bytes())
            self.assertEqual(archive.read("document-02.txt"), (self.root / "source").read_bytes())
            self.assertNotIn(str(self.root), archive.read("index.json").decode())
            self.assertEqual(set(json.loads(archive.read("index.json"))["documents"][0]), {"file", "sha256"})
        self.assertEqual(packet.stat().st_mode & 0o777, 0o600)
        with self.assertRaises(FileExistsError):
            trial.briefs_packet(self.manifest, manifest_id, "cold-start", packet)
        with self.assertRaisesRegex(trial.InvalidTrial, "assignment"):
            trial.record(self.args(manifest_id, preregistered=True), io.StringIO("\n"))
        self.assertFalse(self.log.exists())
        args = self.args(manifest_id, arm="briefs", preregistered=True)
        with self.assertRaisesRegex(trial.InvalidTrial, "approved source for this criterion"):
            trial.record(args, io.StringIO("\nclick c1 other\nverify c1 yes\nmet next_verification c1\n"))
        self.assertNotIn('"event":"summary"', self.log.read_text())
        args.output = self.root / "second-log.jsonl"
        report = trial.record(args, io.StringIO("\nclick c0 other\nverify c0 yes\nclick c1 source\nverify c1 yes\n"
                                                "met next_verification c1\nfinish stopped\n"),
                              iter(range(0, 7_000_000, 1_000_000)).__next__)
        self.assertTrue(report["preregistered_pair"])
        self.assertEqual(report["kind"], "rehearsal")
        self.assertEqual(report["criteria"]["next_verification"]["result"], "met")
        self.assertEqual(report["verified_citation_ms"], 3)
        self.assertEqual(report["facilitator_relevant_click_ms"], 1)


if __name__ == "__main__":
    unittest.main()
