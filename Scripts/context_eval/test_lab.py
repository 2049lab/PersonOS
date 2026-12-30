"""The same isolated runner serves developer CLI and Settings."""
import json
import sys
import unittest
from tempfile import TemporaryDirectory
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from lab import run
from engine import desktop
from scoring import suite


class LabTests(unittest.TestCase):
    def test_trace_matches_real_items_capped_without_new_access(self):
        docs, cases = suite()
        term = cases[12]["question"]
        with desktop(docs) as reader:
            from original_search import RetrievalOptions
            for bad in [{"version": 2}, {"topK": False}, {"topK": 21}, {"mode": "cloud"},
                        {"allowed": {}}, {"readings": "false"}, {"rerank": 1}, {"archive": "/"}]:
                with self.assertRaises(ValueError):
                    RetrievalOptions.parse(bad)
            plain = reader.query(term)
            trace = {}
            self.assertEqual(plain, reader.query(term, trace=trace))
            self.assertTrue(trace["history"])
            self.assertFalse(trace["vectors"])
            filtered = reader.query(term, trace=trace, keys={"L01", "L03"}, limit=1,
                                    options=dict(topK=20, mode="text", revision="current", readings=False))
            self.assertTrue(trace["current"])
            self.assertEqual(trace["limit"], 1)
            self.assertLessEqual(len(filtered), 1)
            self.assertTrue({reader.ids[k] for k in trace["pool"]} <= {"L01", "L03"})
            with reader.withdraw("item", ["L03"]):
                reader.query(term, trace=trace, options=dict(deduplicate=False, rerank=False))
                self.assertNotIn("L03", {reader.ids[k] for k in trace["pool"]})

    def test_example_profiles_select_documented_stages_and_budgets(self):
        docs, cases = suite()
        profiles = {
            "resume-session": ("hybrid", "default", "session", "continue", 2, 1200, True),
            "verify-original": ("text", "default", "original", "verify", 2, 800, False),
            "review-recent": ("hybrid", "recent", "auto", "review", 4, 1800, True),
        }
        with desktop(docs) as reader:
            from original_search import RetrievalOptions
            for name, expected in profiles.items():
                data = json.loads((HERE / "profiles" / f"{name}.json").read_text())
                options = RetrievalOptions.parse(data)
                pipeline, policy = options.pipeline(), options.evidence({})
                self.assertEqual((pipeline.recall, pipeline.ranking, policy.context_type, policy.intent,
                                  options.topK, policy.max_chars, options.readings), expected)
                hits = reader.query(cases[0]["question"], options=data)
                self.assertLessEqual(len(hits), options.topK)

    def test_retrieval_profile_only_narrows_evidence(self):
        docs, cases = suite()
        with desktop(docs) as reader:
            from original_search import RetrievalOptions
            for invalid in [{"ranking": "module:function"}, {"contextType": "unknown"},
                            {"intent": None}, {"maxChars": False}, {"maxChars": 255}, {"maxChars": 16001}]:
                with self.assertRaises(ValueError):
                    RetrievalOptions.parse(invalid)
            profile = dict(contextType="session", intent="continue", maxChars=600, ranking="recent")
            options = RetrievalOptions.parse(profile)
            defaults = options.evidence({})
            self.assertEqual((defaults.context_type, defaults.intent, defaults.max_chars), ("session", "continue", 600))
            explicit = options.evidence(dict(context_type="decision", intent="review", max_chars=300))
            self.assertEqual((explicit.context_type, explicit.intent, explicit.max_chars), ("decision", "review", 300))
            self.assertEqual(RetrievalOptions().evidence({"max_chars": 8000}).max_chars, 8000)
            with self.assertRaises(ValueError):
                options.evidence({"max_chars": 20000})
            trace = {}
            reader.query(cases[0]["question"], trace=trace, options=profile)
            self.assertEqual((trace["contextType"], trace["intent"], trace["maxChars"]),
                             ("session", "continue", 600))

    def test_inspection_and_compare(self):
        docs, cases = suite()
        cmd = dict(action="trace", suite="baseline", question=cases[12]["question"], compare=True,
                   options=dict(topK=1))
        result = run(cmd)
        self.assertNotIn("jobs", result)
        self.assertNotIn("need", result["trace"])
        self.assertEqual(result["trace"]["limit"], 1)
        self.assertEqual(result["defaultTrace"]["limit"], 5)
        for c in result["trace"]["candidates"]:
            self.assertIn(c["excerpt"], docs[c["id"]]["text"])
        with self.assertRaises(ValueError):
            run(dict(cmd, question="＃title"))

    def test_replay_is_bound_to_items_and_settings_do_not_leak_into_prompts(self):
        cmd = dict(action="evaluate", suite="blind")
        report = run(cmd)
        self.assertEqual(len(report["rows"]), 18)
        self.assertIsNone(report["facts"])
        self.assertTrue(report["pinned"])
        short = run(dict(cmd, compact=True))
        self.assertTrue(short["jobs"].keys().isdisjoint(report["jobs"]))
        self.assertEqual(short["summary"], report["summary"])
        row = next(r for r in report["rows"] if r["hits"])
        prompt = json.loads(report["jobs"][row["key"]]["prompt"])
        self.assertEqual(prompt.keys(), {"question", "items"})
        replay = {row["key"]: '{"status":"insufficient","claims":[]}'}
        graded = run(dict(cmd, replay=replay))
        self.assertEqual(graded["facts"]["evaluated"], 1)
        with self.assertRaises(ValueError):
            run(dict(cmd, replay=replay, budget=1))

    def test_custom_set_is_offline_only_and_has_separate_labels(self):
        docs = {"X1": dict(title="装箱单", text="背包放在石阶旁。", source="文件",
                            project="绿篱", at="2025-10-25T00:00:00+08:00")}
        cases = [dict(id="t1", group="物件", question="背包", need={"X1": "放在石阶旁"})]
        with TemporaryDirectory() as directory:
            folder = Path(directory)
            for file, data in [("originals", docs), ("questions", cases), ("facets", {"放在石阶旁": [["石阶旁"]]})]:
                (folder / (file + ".json")).write_text(json.dumps(data))
            report = run(dict(action="evaluate"), fixtures=folder)
            self.assertFalse(report["pinned"])
            self.assertEqual(report["summary"]["complete"], 1)
            key = report["rows"][0]["key"]
            reply = dict(status="answer", claims=[dict(id="X1", quote=docs["X1"]["text"], answer="石阶旁")])
            report = run(dict(action="evaluate", replay={key: reply}), fixtures=folder)
            self.assertEqual(report["strict"]["correct"], 0)
            self.assertEqual(report["facts"]["correct"], 1)
            (folder / "facets.json").write_text(json.dumps({"放在石阶旁": [["别处"]]}))
            with self.assertRaises(ValueError):
                run(dict(action="evaluate"), fixtures=folder)

    def test_both_archives_and_budget(self):
        cmd = dict(action="evaluate", options=dict(topK=1), budget=1, compare=True)
        result = run(cmd)
        self.assertEqual(len(result["jobs"]), 58)
        self.assertEqual(result["summary"]["multi_complete"], 0)
        self.assertEqual(result["delivered"]["hit"], 0)
        self.assertTrue(all(sum(map(len, row["excerpts"].values())) <= 1 for row in result["rows"]))
        self.assertGreater(result["baseline"]["complete"], result["summary"]["complete"])
        self.assertEqual(result["summary"]["insufficient"], 8)
        self.assertEqual(len(run(dict(action="catalog"))["cases"]), 58)


if __name__ == "__main__":
    unittest.main()
