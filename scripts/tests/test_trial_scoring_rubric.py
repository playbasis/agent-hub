import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from trial_scoring_rubric import scoring_policy


class ScoringPolicyTests(unittest.TestCase):
    def setUp(self):
        self.rubric = {
            "schema": "project-memory-trial-rubric/1",
            "assignments": {"P1": {"production": "overview"}},
            "criteria": {"cp1": {
                "answer": {"standard": "Identifies the recorded build.", "sources": []},
                "check": {"standard": "Names the unresolved check.", "sources": ["e1"]},
            }},
        }
        self.checkpoints = {"cp1": {"exercise": "production", "arms": {"overview": [], "briefs": []},
                                    "evidence": ["e1", "e2"]}}
        self.tasks = {"answer": None, "check": None}

    def call(self):
        return scoring_policy(self.rubric, self.checkpoints, "P1", "cp1", "overview", self.tasks, {"check"})

    def test_valid_policy_is_specific_and_does_not_mutate(self):
        before = copy.deepcopy(self.rubric)
        policy = self.call()
        self.assertEqual(policy, {"answer": set(), "check": {"e1"}})
        policy["check"].add("e2")
        self.assertEqual(self.rubric, before)

    def test_assignment_must_match_exercise_and_arm(self):
        for assignment in ({"production": "briefs"}, {"partner": "overview"}, {}, {"production": "other"}):
            with self.subTest(assignment=assignment):
                self.rubric["assignments"]["P1"] = assignment
                with self.assertRaises(ValueError):
                    self.call()

    def test_full_exact_criterion_set(self):
        del self.rubric["criteria"]["cp1"]["answer"]
        with self.assertRaises(ValueError):
            self.call()
        self.rubric["criteria"]["cp1"]["extra"] = {"standard": "Text", "sources": []}
        with self.assertRaises(ValueError):
            self.call()

    def test_sources_are_unique_allowed_and_required(self):
        for sources in ([], ["future"], ["e1", "e1"], [None], "e1"):
            with self.subTest(sources=sources):
                self.rubric["criteria"]["cp1"]["check"]["sources"] = sources
                with self.assertRaises(ValueError):
                    self.call()

    def test_standard_is_neutrally_bounded(self):
        for standard in ("", " \n", "x" * 2001, "bad\x00text", None):
            with self.subTest(standard=standard):
                self.rubric["criteria"]["cp1"]["check"]["standard"] = standard
                with self.assertRaises(ValueError):
                    self.call()
        self.rubric["criteria"]["cp1"]["check"]["standard"] = "x" * 2000
        self.call()

    def test_malformed_shapes_raise_value_error(self):
        for bad in (None, {}, {"schema": "wrong", "assignments": {}, "criteria": {}}):
            with self.subTest(bad=bad):
                self.rubric = bad
                with self.assertRaises(ValueError):
                    self.call()


if __name__ == "__main__":
    unittest.main()
