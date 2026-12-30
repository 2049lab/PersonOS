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

    def test_compare_drafts_use_the_same_scope_and_return_grounded_excerpts(self):
        docs, _ = suite()
        profiles = {p["id"]: p["options"] for p in run({"action": "catalog"})["profiles"]}
        self.assertEqual(set(profiles), {"resume-session", "review-recent", "verify-original"})
        cmd = dict(action="trace", suite="baseline", question="栖帆灯会", compare=True,
                   options=profiles["resume-session"], comparison=profiles["review-recent"])
        report = run(cmd)
        self.assertEqual(report["comparison"], cmd["comparison"])
        self.assertEqual((report["trace"]["limit"], report["defaultTrace"]["limit"]), (2, 4))
        self.assertNotEqual(report["trace"]["returned"], report["defaultTrace"]["returned"])
        self.assertNotIn("jobs", report)
        for result in (report, run(dict(cmd, source="file"))):
            for trace in (result["trace"], result["defaultTrace"]):
                excerpts = trace["excerpts"]
                self.assertEqual([h["id"] for h in excerpts], trace["returned"])
                self.assertEqual(trace["characters"], sum(len(h["excerpt"]) for h in excerpts))
                self.assertLessEqual(trace["characters"], trace["maxChars"])
                for h in excerpts:
                    self.assertEqual(set(h), {"id", "source", "at", "title", "excerpt"})
                    self.assertIn(h["excerpt"], docs[h["id"]]["text"])
                    if result["source"] == "file":
                        self.assertEqual(h["source"], "文件")
        self.assertFalse(run(dict(cmd, compare=False, comparison=None))["trace"]["vectors"])
        with self.assertRaises(ValueError):
            run(dict(cmd, comparison={"allowed": ["L02"]}))
        with self.assertRaises(ValueError):
            run(dict(cmd, compare=False))

    def test_conversation_examples_use_real_turns_without_changing_scored_suites(self):
        catalog = run(dict(action="catalog"))
        self.assertEqual(len(catalog["cases"]), 58)
        trial = catalog["trials"][0]
        options = {p["id"]: p["options"] for p in catalog["profiles"]}
        cmd = dict(action="trace", question=trial["question"], suite=trial["suite"], compare=True,
                   options=options["resume-session"], comparison=options["review-recent"])
        report = run(cmd)
        self.assertEqual(set(report["trace"]["returned"]), {"plan", "test"})
        self.assertEqual({h["source"] for h in report["trace"]["excerpts"]}, {"Codex", "Claude Code"})
        self.assertNotEqual(report["trace"]["returned"], report["defaultTrace"]["returned"][:2])
        turns = {h["id"]: h["quotes"] for h in report["trace"]["excerpts"]}
        self.assertEqual([t["index"] for t in turns["plan"]], [0, 2, 3])
        self.assertEqual([t["role"] for t in turns["test"]], ["user", "assistant", "user"])
        self.assertIn("下一步", turns["test"][-1]["text"])
        self.assertEqual(report["trace"]["characters"], sum(len(t["text"]) for row in turns.values() for t in row))
        self.assertNotIn("jobs", report)
        inferred = run(dict(cmd, options={}, question=catalog["trials"][1]["question"]))
        self.assertEqual(inferred["trace"]["intent"], "continue")
        self.assertEqual(inferred["trace"]["returned"][:2], report["trace"]["returned"])
        narrowed = run(dict(cmd, source="file"))
        self.assertFalse(narrowed["trace"]["returned"])
        self.assertTrue(narrowed["defaultTrace"]["returned"])
        with self.assertRaises(ValueError):
            run(dict(cmd, action="evaluate"))

    def test_title_matches_are_visible_without_inventing_body_evidence(self):
        result = run(dict(action="trace", suite="discussions", question="航线和试航安排",
                          compare=True, comparison=dict(topK=1)))
        for trace in (result["trace"], result["defaultTrace"]):
            row, = trace["excerpts"]
            self.assertEqual(row["title"], "航线和试航安排")
            self.assertNotIn("quotes", row)
            self.assertNotIn("excerpt", row)
            self.assertEqual(trace["characters"], 0)

    def test_multiturn_quotes_are_bound_to_the_original_speaker_time_and_range(self):
        from lab import discussions

        docs, trials = discussions()
        with desktop(docs) as reader:
            hits = reader.query(trials[0]["question"], options=dict(contextType="session", intent="continue"))
            hit = next(h for h in hits if h["id"] == "plan")
            link = hit["citations"][0]
            quote, = reader.verified_quotes("plan", docs["plan"], [dict(link, offset=1, length=2)])
            self.assertEqual(quote["text"], docs["plan"]["turns"][quote["index"]]["text"][1:3])
            for change in (dict(offset=-1), dict(length=0), dict(length=999), dict(length=True),
                           dict(at="2024-01-01T00:00:00Z"), dict(id="unknown"), dict(role="system")):
                with self.subTest(change=change), self.assertRaises(ValueError):
                    reader.verified_quotes("plan", docs["plan"], [dict(link, **change)])
            with self.assertRaises(ValueError):
                reader.verified_quotes("plan", docs["test"], [link])

    def test_comparing_two_profiles_in_evaluation_does_not_change_prompt_or_grade(self):
        cmd = dict(action="evaluate", suite="blind", options={"topK": 2})
        alternate = {"topK": 1, "ranking": "recent"}
        report = run(dict(cmd, compare=True, comparison=alternate))
        self.assertEqual(report["baseline"], run(dict(cmd, options=alternate))["summary"])
        original = run(cmd)
        for key in ("summary", "jobs", "delivered"):
            self.assertEqual(report[key], original[key])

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
