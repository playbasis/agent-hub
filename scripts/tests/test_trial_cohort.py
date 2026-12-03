import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import project_memory_trial as trial
import trial_cohort


class CohortTests(unittest.TestCase):
    def setUp(self):
        self.assignments = {"a": {"production": "overview", "partner": "briefs"},
                            "b": {"production": "briefs", "partner": "overview"}}
        self.checkpoints = {"p1": {"id": "p1", "exercise": "production", "as_of": "2026-01-01T00:00:00+00:00",
                                   "arms": {"overview": [], "briefs": []}},
                            "intro": {"id": "intro", "exercise": "first-visit", "as_of": "2026-01-02T00:00:00+00:00",
                                      "arms": {"overview": []}}}

    def attempt(self, person="a", **updates):
        summary = trial.Attempt(dict(self.checkpoints["p1"], evidence=[])).summary("completed")
        for row in summary["criteria"].values():
            row["result"] = "met"
        summary["counts"] = {"unsupported": 0, "irrelevant": 0}
        summary["verified_citation_ms"] = 1000
        result = {"participant": person, "facilitator": "fac", "checkpoint": "p1",
                  "arm": self.assignments[person]["production"], "kind": "uncoached-human",
                  "strict": True, "outcome": "completed", "summary": summary, "complete_log": True}
        result.update(updates)
        return result

    def aggregate(self, attempts):
        return trial_cohort.aggregate(self.checkpoints, self.assignments, attempts, trial.TASKS)

    def cell(self, result, arm="overview"):
        return next(x for x in result["checkpoints"][0]["arms"] if x["arm"] == arm)

    def test_absent_and_first_visit_are_separate(self):
        result = self.aggregate([])
        cell = self.cell(result)
        self.assertEqual((cell["enrolled"], cell["observed"], cell["missing"]), (1, 0, 1))
        self.assertIsNone(cell["counts"]["unsupported"]["total"])
        self.assertIsNone(cell["criterion_citation_ms"]["mean"])
        self.assertEqual(result["contrasts"], [])
        self.assertIsNone(result["checkpoints"][1]["arms"][0]["enrolled"])

    def test_complete_contrast_and_no_private_fields(self):
        first, second = self.attempt(), self.attempt("b")
        second["summary"]["criteria"]["authority_premise"]["result"] = "missed"
        first["summary"]["note"] = "private note /secret/path"
        result = self.aggregate([first, second, {"kind": "rehearsal"}, {"kind": "model-assisted"}])
        self.assertEqual(result["contrasts"][0]["criterion_met_rate_difference"]["authority_premise"], 1)
        self.assertEqual(self.cell(result)["counts"]["unsupported"]["total"], 0)
        self.assertEqual(self.cell(result)["criterion_citation_ms"]["mean"], 1000)
        encoded = json.dumps(result)
        self.assertNotIn("private note", encoded)
        self.assertNotIn('"participant":', encoded)
        self.assertNotIn("/secret/path", encoded)

    def test_repeat_excluded_without_cherry_picking(self):
        result = self.aggregate([self.attempt(), self.attempt(), self.attempt("b")])
        cell = self.cell(result)
        self.assertEqual((cell["observed"], cell["ambiguous_repeats"], cell["included"]), (1, 1, 0))
        self.assertEqual(result["contrasts"], [])

    def test_interrupted_incomplete_and_unobserved(self):
        a = self.attempt(outcome="interrupted", complete_log=False)
        a["summary"]["outcome"] = "interrupted"
        a["summary"]["criteria"]["authority_premise"]["result"] = "missed"
        a["summary"]["criteria"]["recorded_build"]["result"] = "unobserved"
        a["summary"]["counts"] = {"unsupported": None, "irrelevant": 0}
        result = self.aggregate([a, self.attempt("b")])
        cell = self.cell(result)
        self.assertEqual(cell["outcomes"]["interrupted"], 1)
        self.assertEqual(cell["incomplete_logs"], 1)
        self.assertEqual(cell["criteria"]["authority_premise"]["missed"], 1)
        self.assertEqual(cell["criteria"]["recorded_build"]["unobserved"], 1)
        self.assertIsNone(cell["counts"]["unsupported"]["total"])
        self.assertEqual(result["contrasts"], [])

    def test_missing_sequence_proof_blocks_contrast(self):
        result = self.aggregate([self.attempt(sequence_verified=False), self.attempt("b")])
        self.assertEqual(self.cell(result)["order_unverified"], 1)
        self.assertEqual(self.cell(result)["observed"], 1)
        self.assertEqual(result["contrasts"], [])

    def test_ineligible_humans_are_observed_but_cannot_improve_metrics(self):
        self.assignments.update({"c": {"production": "overview"}, "d": {"production": "overview"}})
        missed = self.attempt()
        missed["summary"]["criteria"]["authority_premise"]["result"] = "missed"
        result = self.aggregate([missed, self.attempt("c", strict=False),
                                 self.attempt("d", sequence_verified=False)])
        cell = self.cell(result)
        self.assertEqual((cell["enrolled"], cell["observed"], cell["outcomes"]["completed"]), (3, 3, 3))
        self.assertEqual(cell["metric_eligibility"], {"eligible": 1, "unique_observed_denominator": 3,
                                                       "non_strict": 1, "order_unverified": 1})
        criterion = cell["criteria"]["authority_premise"]
        self.assertEqual((criterion["met"], criterion["missed"], criterion["denominator"]), (0, 1, 1))
        self.assertEqual(criterion["enrolled_met_fraction_bounds"], {"lower": 0.0, "upper": 2 / 3})
        self.assertEqual(cell["counts"]["unsupported"]["denominator"], 1)
        self.assertEqual(cell["criterion_citation_ms"]["observed"], 1)

    def test_no_date_mixing_and_nonstrict_citation(self):
        self.checkpoints["p2"] = dict(self.checkpoints["p1"], id="p2", as_of="2026-01-03T00:00:00+00:00")
        result = self.aggregate([self.attempt(strict=False), self.attempt("b", checkpoint="p2")])
        self.assertEqual(result["contrasts"], [])
        self.assertIsNone(self.cell(result)["criterion_citation_ms"]["mean"])

    def test_invalid_enrollment_arm_and_outcome_fail_closed(self):
        for attempt in (self.attempt(arm="briefs"), self.attempt(participant="other"), self.attempt(outcome="timeout")):
            with self.subTest(attempt=attempt), self.assertRaises(ValueError):
                self.aggregate([attempt])
        self.assignments["a"]["production"] = "invalid"
        with self.assertRaises(ValueError):
            self.aggregate([])

    def test_bounds_cover_missing_unobserved_repeat_and_known_miss(self):
        self.assignments.update({"c": {"production": "overview"}, "d": {"production": "overview"},
                                 "e": {"production": "overview"}})
        missed = self.attempt()
        missed["summary"]["criteria"]["authority_premise"]["result"] = "missed"
        repeated = self.attempt("c")
        unobserved = self.attempt("d")
        unobserved["summary"]["criteria"]["authority_premise"]["result"] = "unobserved"
        cell = self.cell(self.aggregate([missed, repeated, repeated, unobserved]))
        self.assertEqual(cell["criteria"]["authority_premise"]["enrolled_met_fraction_bounds"],
                         {"lower": 0.0, "upper": 0.75})

    def test_single_workstream_one_sided_and_null_citation_contrast(self):
        self.assignments = {"a": {"production": "overview"}, "b": {"production": "overview"}}
        result = self.aggregate([self.attempt(), self.attempt("b")])
        self.assertEqual(result["contrasts"], [])
        self.assignments["b"]["production"] = "briefs"
        a = self.attempt()
        a["summary"]["verified_citation_ms"] = None
        result = self.aggregate([a, self.attempt("b")])
        contrast = result["contrasts"][0]
        self.assertIsNone(contrast["mean_criterion_citation_ms_difference"])
        self.assertEqual(contrast["mean_count_difference_per_participant"]["unsupported"], 0)
        self.assertIn("non-confirmatory", contrast["interpretation"])

    def test_first_visit_observed_only_same_person_deadlines(self):
        self.assignments = {}
        self.checkpoints = {"intro": self.checkpoints["intro"]}
        summary = trial.Attempt(dict(self.checkpoints["intro"], evidence=[])).summary("completed")
        first = {"participant": "visitor1", "facilitator": "fac", "checkpoint": "intro", "arm": "overview",
                 "kind": "uncoached-human", "strict": False, "outcome": "completed", "summary": summary, "complete_log": True}
        import copy
        second = copy.deepcopy(first)
        second["participant"] = "visitor2"
        keys = [k for k, v in trial.TASKS["first-visit"].items() if v == 30]
        for index, key in enumerate(keys):
            selected = first if index == 0 else second
            selected["summary"]["criteria"][key].update(result="met", by_deadline=True)
        result = self.aggregate([first, second])
        cell = result["checkpoints"][0]["arms"][0]
        self.assertIsNone(cell["enrolled"])
        self.assertIsNone(cell["missing"])
        self.assertEqual(cell["observed"], 2)
        self.assertTrue(cell["deadlines"]["30"]["each_criterion_met_by_someone"])
        self.assertEqual(cell["deadlines"]["30"]["all_criteria_met_by_same_person"], 0)
        self.assertIsNone(cell["criteria"][keys[0]]["enrolled_met_fraction_bounds"])
        self.assertEqual(cell["all_first_visit_requirements"]["met_by_same_person"], 0)
        first["summary"]["verified_citation_ms"] = 13
        first["summary"]["criteria"]["opened_unresolved_evidence"].update(result="met", by_deadline=True, elapsed_ms=375)
        sample = self.aggregate([first, second])["checkpoints"][0]["arms"][0]["criterion_citation_ms"]
        self.assertEqual((sample["mean"], sample["observed"], sample["denominator"]), (375, 1, 2))
        for key, seconds in trial.TASKS["first-visit"].items():
            first["summary"]["criteria"][key]["result"] = "met"
            if seconds is not None:
                first["summary"]["criteria"][key]["by_deadline"] = True
        second["complete_log"] = False
        cell = self.aggregate([first, second])["checkpoints"][0]["arms"][0]
        self.assertEqual(cell["all_first_visit_requirements"], {"met_by_same_person": 1,
            "completed_fully_logged_denominator": 1, "unique_observed_denominator": 2})
        first["summary"]["criteria"]["monday_choice"]["result"] = "unobserved"
        self.assertEqual(self.aggregate([first])["checkpoints"][0]["arms"][0]["all_first_visit_requirements"]["met_by_same_person"], 0)


if __name__ == "__main__":
    unittest.main()
