import importlib.util
from pathlib import Path
import unittest


SPEC = importlib.util.spec_from_file_location("trial_source_chain", Path(__file__).resolve().parents[1] / "trial_source_chain.py")
chain = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(chain)


class OriginalChainTests(unittest.TestCase):
    def setUp(self):
        self.inputs = {
            "doc1": {"kind": "brief", "sha256": "1" * 64},
            "doc2": {"kind": "brief", "sha256": "2" * 64},
            "ev1": {"kind": "evidence", "sha256": "1" * 64, "scope": "production",
                    "basis": "observation", "effective_on": "2026-11-01", "available_at": "2026-11-02T09:00:00+07:00"},
            "ev2": {"kind": "evidence", "sha256": "2" * 64, "scope": "partner",
                    "basis": "plan", "effective_on": "2026-12-01", "available_at": "2026-11-03T09:00:00+07:00"},
            "rubric": {"kind": "rubric", "sha256": "3" * 64},
        }
        self.checkpoint = {"as_of": "2026-11-04T09:00:00+07:00", "evidence": ["ev1", "ev2"],
                           "arms": {"briefs": ["doc2", "doc1"]}}

    def test_preserves_document_order_and_source_metadata(self):
        result = chain.original_chain(self.inputs, self.checkpoint)
        self.assertEqual([row["document_id"] for row in result], ["doc2", "doc1"])
        self.assertEqual([row["evidence_id"] for row in result], ["ev2", "ev1"])
        self.assertEqual(result[0], {"document_id": "doc2", "evidence_id": "ev2", "sha256": "2" * 64,
                                     "scope": "partner", "basis": "plan", "effective_on": "2026-12-01",
                                     "available_at": "2026-11-03T09:00:00+07:00"})

    def test_rejects_repeated_missing_and_ambiguous_entries(self):
        for briefs, evidence in [(["doc1", "doc1"], ["ev1", "ev2"]),
                                 (["doc1"], ["ev1", "ev2"]),
                                 (["doc1", "doc2"], ["ev1", "ev1"])]:
            with self.subTest(briefs=briefs, evidence=evidence), self.assertRaises(ValueError):
                chain.original_chain(self.inputs, self.checkpoint | {"arms": {"briefs": briefs}, "evidence": evidence})
        self.inputs["ev2"]["sha256"] = "1" * 64
        with self.assertRaises(ValueError):
            chain.original_chain(self.inputs, self.checkpoint)

    def test_rejects_unmatched_and_excluded_digest_aliases(self):
        self.inputs["doc2"]["sha256"] = "4" * 64
        with self.assertRaises(ValueError):
            chain.original_chain(self.inputs, self.checkpoint)
        self.inputs["doc2"]["sha256"] = "2" * 64
        for kind in ("rubric", "profile", "activity", "register", "binary"):
            with self.subTest(kind=kind):
                self.inputs["other"] = {"kind": kind, "sha256": "2" * 64}
                with self.assertRaises(ValueError):
                    chain.original_chain(self.inputs, self.checkpoint)

    def test_enforces_availability_and_observation_dates(self):
        self.inputs["ev1"]["available_at"] = "2026-11-04T02:00:01Z"
        with self.assertRaises(ValueError):
            chain.original_chain(self.inputs, self.checkpoint)
        self.inputs["ev1"]["available_at"] = "2026-11-02T09:00:00+07:00"
        self.inputs["ev1"]["effective_on"] = "2026-11-03"
        with self.assertRaises(ValueError):
            chain.original_chain(self.inputs, self.checkpoint)


if __name__ == "__main__":
    unittest.main()
