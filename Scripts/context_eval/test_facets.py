"""Negative controls for fact scoring. No provider or personal archive required."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from answers import judge, request, summarize_outputs
from facets import RUBRIC, contains, grade
from test_consumer import ABSTAIN, DOCS, QUESTIONS, answer, evidence, suite


def facts(row, response):
    return grade(row, response, judge(row, response))


class FactTests(unittest.TestCase):
    def test_facet_labels_have_verbatim_support_and_nonempty_targets(self):
        matched = set()
        for docs, cases in (suite(), (DOCS, QUESTIONS.values())):
            for case in cases:
                if case["need"]:
                    self.assertTrue(any(RUBRIC.get(v, [[v]]) for v in case["need"].values()))
                for key, label in case["need"].items():
                    if label in RUBRIC:
                        matched.add(label)
                        for field in RUBRIC[label]:
                            self.assertTrue(field and all(v and v in docs[key]["text"] for v in field))
        self.assertEqual(matched, RUBRIC.keys())

    def test_disjoint_parts_versus_repetition(self):
        row = evidence("H10", "D09")
        first, second = ("D09", "调音扳手"), ("D09", "乐手")
        both = answer(first, second)
        self.assertFalse(judge(row, both)["correct"])
        self.assertTrue(facts(row, both)["correct"])
        self.assertEqual(facts(row, answer(first, first))["errors"], ["incomplete", "repeat"])
        self.assertFalse(facts(row, answer(second))["correct"])
        self.assertIn("wrong_fact", facts(row, answer(("D09", "午场")))["errors"])

    def test_wrong_quote_project_number_and_identity(self):
        self.assertFalse(contains("HX170", "HX17"))
        for row, response, error in [
            (evidence("H01", "D02"), answer(("D02", "北隧道")), "wrong_fact"),
            (evidence("H01", "D02", "D03"), answer(("D03", "周三清晨")), "stale"),
            (evidence("H05", "D05", "D06"), answer(("D06", "字幕")), "namesake"),
            (evidence("H10", "D08", "D09"), answer(("D08", "检票员")), "other_project"),
            (evidence("H10", "D09"), answer(("D09", "检票员")), "unbacked_answer"),
            (evidence("H15", "D16"), answer(("D16", "二十三元")), "should_abstain"),
            (evidence("H10", "D09"), answer(("D08", "检票员")), "not_delivered"),
        ]:
            self.assertIn(error, facts(row, response)["errors"])
        response = answer(("D09", "乐手"))
        response["claims"][0]["quote"] += "伪造"
        self.assertIn("misquote", facts(evidence("H10", "D09"), response)["errors"])

    def test_supporting_source_is_counted_separately(self):
        row = evidence("H14", "D15", "D16")
        response = answer(("D16", "柏木里六号"), ("D16", "二十三元"))
        self.assertEqual(facts(row, response)["uncited"], ["D15"])
        self.assertTrue(facts(row, response)["correct"])
        self.assertFalse(facts(evidence("H14", "D16"), response)["correct"])

    def test_correct_abstention_is_not_retrieval_success(self):
        rows = [evidence("H03", "D02"), evidence("H16"), evidence("H05", "D05")]
        result = summarize_outputs(rows, {request(r)[0]: ABSTAIN for r in rows})
        self.assertEqual(result["facts"]["correct"], 2)
        self.assertEqual(result["facts"]["end_to_end"], 1)
        self.assertIsNone(summarize_outputs(rows, {})["facts"])
        self.assertFalse(facts(rows[1], "{}")["correct"])


if __name__ == "__main__":
    unittest.main()
