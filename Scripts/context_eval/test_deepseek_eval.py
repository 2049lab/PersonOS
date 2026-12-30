"""No network, route or credentials. Test the synthetic data gate and audit only."""

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import answers
from deepseek_eval import CORPORA, citation_audit, synthetic_rows
from scoring import suite
from test_consumer import answer, evidence, item


class DeepSeekChecks(unittest.TestCase):
    def reports(self):
        reports = {}
        for name, digest in CORPORA.items():
            _, cases = suite(HERE if name == "baseline" else HERE / "blind")
            reports[name] = dict(corpus_sha256=digest, rows=[
                dict(delivered=dict(id=q["id"], question=q["question"], items=[])) for q in cases])
        reports["blind"]["rows"][0]["delivered"]["items"] = [item("D02")]
        return reports

    def test_preflight_rejects_changed_data_before_sending(self):
        self.assertEqual(len(synthetic_rows(self.reports())), 58)
        for field in ("text", "note", "created", "title", "source", "kind"):
            reports = self.reports()
            reports["blind"]["rows"][0]["delivered"]["items"][0][field] = "changed"
            with self.subTest(field=field), self.assertRaises(ValueError):
                synthetic_rows(reports)
        reports = self.reports()
        reports["blind"]["rows"][-1]["delivered"]["question"] = "changed"
        with self.assertRaises(ValueError):
            synthetic_rows(reports)

    def test_quote_audit_distinguishes_short_answer_and_missing_source(self):
        row = evidence("H14", "D15", "D16")
        key, _ = answers.request(row)
        reply = answer(("D16", "二十三元"))
        scores = answers.summarize_outputs([row], {key: json.dumps(reply)})
        audit = citation_audit([row], scores)
        self.assertEqual(audit["omitted"], {"H14": ["D15"]})
        self.assertEqual(audit["fact_in_quote_only"], 1)
        self.assertEqual(audit["wrong_source"], 0)
        self.assertEqual(audit["unverifiable_quote"], 0)

    def test_stale_source_and_misquote_are_separate(self):
        row = evidence("H01", "D03", "D02")
        key, _ = answers.request(row)
        reply = answer(("D03", "周三清晨"), ("D02", "周四午后"))
        reply["claims"][1]["quote"] = "周四午后改乘火车"
        scores = answers.summarize_outputs([row], {key: json.dumps(reply)})
        audit = citation_audit([row], scores)
        self.assertEqual(audit["wrong_source"], 1)
        self.assertEqual(audit["unverifiable_quote"], 1)
        self.assertEqual(audit["omitted"], {"H01": ["D02"]})


if __name__ == "__main__":
    unittest.main()
