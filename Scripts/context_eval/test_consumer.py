"""Offline evaluator tests only. Hand-authored responses never enter product metrics."""

import json
import sys
import unittest
from contextlib import redirect_stdout
from io import StringIO
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from answers import judge, request, summarize_outputs
from consumer import GAPS, delivery, outputs
from engine import CHANNELS
from scoring import suite

DOCS, CASES = suite(HERE / "blind")
QUESTIONS = {q["id"]: q for q in CASES}
ABSTAIN = dict(status="insufficient", claims=[])


def item(key):
    doc = DOCS[key]
    channel, _, source = CHANNELS[doc["source"]]
    return dict(id=key, title=doc["title"], text=doc["text"], source=source,
                created=datetime.fromisoformat(doc["at"]).timestamp(),
                kind=dict(agents="session", manual="note", files="file")[channel])


def evidence(question, *keys):
    return delivery(DOCS, QUESTIONS[question], [item(k) for k in keys])


def answer(*claims):
    return dict(status="answer", claims=[dict(id=k, quote=DOCS[k]["text"], answer=a) for k, a in claims])


class ConsumerChecks(unittest.TestCase):
    def test_disjoint_corpora_and_explicit_gap_sources(self):
        docs, baseline = suite()
        self.assertEqual((len(baseline), len(CASES)), (40, 18))
        self.assertTrue(docs.keys().isdisjoint(DOCS))
        self.assertTrue({q["question"] for q in baseline}.isdisjoint(q["question"] for q in CASES))
        cases = {q["id"]: q for q in baseline + CASES}
        for qid, gaps in GAPS.items():
            self.assertFalse(cases[qid]["need"])
            for key, quote in gaps.items():
                self.assertIn(quote, (docs | DOCS)[key]["text"])

    def test_prompt_includes_only_received_material(self):
        row = evidence("H03", "D04")
        digest, prompt = request(row)
        self.assertEqual(json.loads(prompt["prompt"]), dict(question=row["question"], items=row["items"]))
        self.assertNotIn("北隧道", str(prompt))
        self.assertNotIn("D02", str(prompt))
        self.assertNotEqual(digest, request(evidence("H03", "D04", "D02"))[0])

    def test_delivery_identity_and_text_must_match(self):
        for changes in [dict(title="别的标题"), dict(text="假引文"), dict(created=1), dict(kind="session")]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                delivery(DOCS, QUESTIONS["H05"], [dict(item("D05"), **changes)])

    def test_two_required_facts_and_subset(self):
        full = evidence("H03", "D02", "D04")
        partial = evidence("H03", "D04")
        response = answer(("D02", "北隧道"), ("D04", "芦花埠西阶"))
        self.assertTrue(judge(full, json.dumps(response))["correct"])
        self.assertIn("false_abstention", judge(full, ABSTAIN)["errors"])
        self.assertEqual(partial["support"], "partial")
        self.assertTrue(judge(partial, ABSTAIN)["correct"])
        self.assertIn("not_delivered", judge(partial, response)["errors"])
        self.assertIn("should_abstain", judge(partial, answer(("D04", "芦花埠西阶")))["errors"])

    def test_stale_current_but_valid_history(self):
        now = evidence("H01", "D03", "D02")
        self.assertIn("stale", judge(now, answer(("D03", "周三清晨")))["errors"])
        self.assertTrue(judge(now, answer(("D02", "周四午后")))["correct"])
        history = evidence("H02", "D03", "D02")
        self.assertTrue(judge(history, answer(("D03", "先走沿湖路"), ("D02", "封闭施工")))["correct"])

    def test_correct_fact_cannot_hide_a_bad_extra_citation(self):
        person = evidence("H05", "D05", "D06")
        extra = answer(("D05", "折叠幕框"), ("D06", "越南语字幕"))
        self.assertIn("namesake", judge(person, extra)["errors"])
        project = evidence("H10", "D09", "D08")
        self.assertIn("other_project", judge(project, answer(("D08", "交给检票员")))["errors"])

    def test_quote_must_be_verbatim_and_back_the_answer(self):
        row = evidence("H01", "D02")
        response = answer(("D02", "周四午后"))
        response["claims"][0]["quote"] = "周四午后改乘火车"
        self.assertIn("misquote", judge(row, response)["errors"])
        self.assertIn("unbacked_answer", judge(row, answer(("D02", "周三清晨")))["errors"])
        self.assertIn("missing_fact", judge(row, answer(("D02", "北隧道")))["errors"])

    def test_duplicate_fact_does_not_cover_missing_half(self):
        row = evidence("H13", "D11", "D12", "D10")
        repeated = answer(("D12", "七十二席"), ("D11", "七十二席"))
        self.assertEqual(set(judge(row, repeated)["errors"]), {"repeat", "incomplete"})

    def test_negative_evidence_and_unrelated_number(self):
        row = evidence("H15", "D15", "D16")
        self.assertEqual(row["support"], "explicit_gap")
        self.assertEqual(evidence("H15", "D16")["support"], "no_basis")
        self.assertTrue(judge(row, ABSTAIN)["correct"])
        wrong = answer(("D16", "运费二十三元"))
        self.assertIn("wrong_evidence", judge(row, wrong)["errors"])

    def test_replay_cannot_cross_changed_grant_or_consume_labels(self):
        row = evidence("H03", "D02", "D04")
        subset = evidence("H03", "D02")
        report = dict(rows=[{"delivered": row}], first_rows=[subset])
        args = SimpleNamespace(prompts=True, replay=None, generate=False)
        stream = StringIO()
        with redirect_stdout(stream):
            outputs(None, {"blind": report}, args)
        jobs = json.loads(stream.getvalue())
        full_key, _ = request(row)
        self.assertEqual(len(jobs), 2)
        self.assertIn(full_key, jobs)
        with TemporaryDirectory() as folder:
            args.prompts = False
            args.replay = Path(folder) / "responses.json"
            args.replay.write_text(json.dumps({full_key: ABSTAIN}))
            outputs(None, {"blind": report}, args)
            self.assertEqual(report["output"]["provider"], "offline_replay")
            self.assertEqual(report["output"]["all"]["summary"]["correct"], 0)
            self.assertEqual(report["output"]["first_only"]["uncovered"], 1)
            args.replay.write_text(json.dumps({"stale": ABSTAIN}))
            with self.assertRaises(ValueError):
                outputs(None, {"blind": report}, args)

    def test_missing_generation_never_gets_credit(self):
        rows = [evidence("H05", "D05"), evidence("H17", "D11")]
        self.assertIsNone(summarize_outputs(rows, {})["summary"])
        key, _ = request(rows[1])
        result = summarize_outputs(rows, {key: ABSTAIN})
        self.assertEqual((result["evaluated"], result["uncovered"]), (1, 1))
        self.assertEqual(result["summary"]["negative_abstained"], 1)
        for malformed in ("{}", {"status": "insufficient", "claims": [], "answer": "九十"},
                          '{"status":"answer","status":"insufficient","claims":[]}', answer()):
            self.assertEqual(judge(rows[1], malformed)["status"], "invalid")


if __name__ == "__main__":
    unittest.main()
