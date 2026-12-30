"""Exercise the public request boundary against synthetic Agent conversations."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_session_ranking import sessions


# All rows are sessions. An Agent name or a recent timestamp cannot decide the task.
TOPIC = "苔原标本"
ROWS = [
    ("project", "项目进展", "苔原标本项目总体进展：一期里程碑是完成一百份编目。目前完成六成，风险是雨季。"),
    ("person", "成员分工", "苔原标本负责人是洛秋，项目联系人是陈雁，她是我的同事，负责外联。"),
    ("event", "日程", "苔原标本展览开幕活动定在六月十二日下午两点，地点是高地博物馆。"),
    ("preference", "习惯", "制作苔原标本时，我通常偏好使用白色标签，习惯先编号再装箱。"),
    ("work", "采集记录", "苔原标本这周要完成采集和编号，怎么安排？",
     "苔原标本已完成采集和编号，下一步要把每个样本的海拔补到表格里。"),
    ("choice", "装箱决策", "苔原标本决定采用纸盒，放弃塑料袋，因为纸盒透气并且便于叠放。"),
    ("study", "保湿调研", "苔原标本调研结果：对比三种保湿剂，研究结论是水凝胶保持湿度最久。"),
    *[(f"ask{i}", TOPIC, f"第{i}次问，你还记得苔原标本吗？", "你想找苔原标本的聊天记录吗？",
       "请再查一下苔原标本。") for i in range(8)],
]
AGENTS = {"work": "Claude Code", "choice": "ChatGPT", "study": "Gemini CLI"}


class ContextIntent(unittest.TestCase):
    def test_identical_terms_select_different_evidence_before_truncation(self):
        with sessions(ROWS, agents=AGENTS) as (search, ids):
            for context_type, intent, key, phrase in [
                ("session", "continue", "work", "下一步"),
                ("project", "review", "project", "里程碑"),
                ("person", "review", "person", "陈雁"),
                ("event", "review", "event", "六月十二日"),
                ("preference", "review", "preference", "白色标签"),
                ("decision", "review", "choice", "因为"),
                ("knowledge", "research", "study", "对比"),
                ("session", "research", "study", "对比"),
            ]:
                with self.subTest(context_type=context_type, intent=intent):
                    hits = search(TOPIC, limit=1, context_type=context_type, intent=intent)
                    self.assertEqual(list(hits), [key])
                    hit = hits[key]
                    self.assertEqual((hit["item"], hit["version"], hit["raw"]), (ids[key], 1, True))
                    self.assertIn(phrase, hit["excerpt"])
                    self.assertEqual(hit["focus"], TOPIC)
                    citation = hit["citations"][0]
                    row = next(row for row in ROWS if row[0] == key)
                    line = row[2 + int(citation["id"].split("-")[-1])]
                    start = citation["offset"]
                    self.assertIn(hit["excerpt"], line[start:start + citation["length"]])

    def test_source_intersects_access_before_selection_and_copy_grouping(self):
        rows = [("cedar", "Grow", "苔原标本已完成，下一步去称重。"),
                ("maple", "Grow", "苔原标本已完成，下一步去称重。")]
        with sessions(rows, agents={"maple": "Claude Code"}) as (search, ids):
            options = dict(context_type="session", intent="continue")
            self.assertEqual(list(search(TOPIC, source="claude", **options)), ["maple"])
            single = search(TOPIC, source="codex", **options)
            self.assertEqual(list(single), ["cedar"])
            self.assertNotIn("copies", single["cedar"])
            self.assertEqual(search(TOPIC, source="codex", stale=["cedar"], **options), {})
            self.assertEqual(search(TOPIC, source="claude", exclude=["maple"], **options), {})
            for unavailable in ("manual", "browser", "files", "wechat", "gemini"):
                self.assertEqual(search(TOPIC, source=unavailable, **options), {})
            combined = search(TOPIC, source="agents", **options)
            self.assertEqual(combined["maple"]["copies"], {ids["cedar"]: 1})
            for invalid in ("all", "Claude Code", "", 42):
                with self.assertRaises(ValueError):
                    search(TOPIC, source=invalid)

    def test_explicit_controls_override_inferred_continuation(self):
        prompt = "接着上次的苔原标本继续做"
        with sessions(ROWS, agents=AGENTS) as (search, _):
            self.assertEqual(list(search(prompt, limit=1)), ["work"])
            selected = search(prompt, context_type="decision", intent="review", limit=1)
            self.assertEqual(list(selected), ["choice"])
            self.assertEqual(selected["choice"]["focus"], TOPIC)

    def test_continue_includes_a_reply_without_the_keyword_but_not_the_next_topic(self):
        answer = "   🪵 We finished drying the first batch. Next step: photograph the grain on each piece."
        rows = [
            ("work", "Carving", "How do we prepare Driftwood for carving?", answer,
             "When does the museum close?", "Six o'clock."),
            ("ask", "Driftwood", "Do you remember the Driftwood chat?", "Should I look up Driftwood again?"),
        ]
        with sessions(rows) as (search, _):
            hits = search("Driftwood", context_type="session", intent="continue", max_chars=256, limit=1)
            self.assertEqual(list(hits), ["work"])
            prompt, reply = hits["work"]["citations"]
            self.assertEqual((prompt["id"], reply["id"]), ("turn-000000000", "turn-000000001"))
            self.assertEqual(reply["role"], "assistant")
            start = reply["offset"]
            self.assertEqual(answer[start:start + reply["length"]], answer.strip())
            verified = search("Driftwood", context_type="original", intent="verify")
            self.assertEqual(verified["work"]["citations"], [prompt])

    def test_adjacent_terms_keep_their_own_locations_among_repeated_lookups(self):
        rows = [
            ("decision", "山地林线", "山地林线用哪个频段？", "采用 FX 频段，下一步安排发射校准。"),
            ("work", "山地林线", "山地林线 FX 的设备如何准备？", "先更换天线，再记录电压。"),
            *[(f"echo{i}", "查询", "再找一下山地林线 FX 的原讨论。", f"第{i}次检索。") for i in range(12)]
        ]
        with sessions(rows, agents={"decision": "Claude Code"}) as (search, _):
            options = dict(context_type="session", intent="continue", max_chars=600, limit=4)
            hits = search("山地林线 FX", **options)
            self.assertEqual(list(hits)[:2], ["decision", "work"])
            self.assertEqual([c["role"] for c in hits["decision"]["citations"]], ["user", "assistant"])
            self.assertEqual(hits["decision"]["focus"], "山地林线")
            self.assertNotIn("decision", search("山地林线 FX", source="codex", **options))
            self.assertEqual(list(search("山地林线 FX", source="claude", **options)), ["decision"])

    def test_continue_never_widens_scope_or_reuses_stale_rankings(self):
        with sessions(ROWS, agents=AGENTS) as (search, ids):
            options = dict(context_type="session", intent="continue")
            self.assertEqual(next(iter(search(TOPIC, **options))), "work")
            for constraint in [dict(exclude=["work"]), dict(stale=["work"])]:
                hits = search(TOPIC, **constraint, **options)
                self.assertNotIn("work", hits)
                for hit in hits.values():
                    self.assertNotIn(ids["work"], hit.get("copies", {}))
                    self.assertNotIn("海拔", hit["excerpt"])
            self.assertEqual(next(iter(search(TOPIC, **options))), "work")

    def test_budget_limits_verbatim_evidence_across_results(self):
        rows = [(f"case{i}", "Tide pool", chr(65 + i) * 270 + " 🌊 tidepool " + chr(97 + i) * 170)
                for i in range(4)]
        texts = {key: text for key, _, text in rows}
        with sessions(rows) as (search, _):
            def fetch(budget):
                return search("tidepool", context_type="original", intent="verify", max_chars=budget)

            full = fetch(4000)
            short = fetch(256)
            self.assertGreater(sum(len(h["excerpt"]) for h in full.values()), 256)
            self.assertTrue(short)
            self.assertEqual(next(iter(short)), next(iter(full)))
            self.assertLessEqual(sum(len(h["excerpt"]) for h in short.values()), 256)
            self.assertLessEqual(sum(c["length"] for h in short.values() for c in h["citations"]), 256)
            for key, hit in short.items():
                self.assertTrue(hit["raw"] and hit["citations"])
                self.assertIn("tidepool", hit["excerpt"])
                first = hit["citations"][0]
                start = first["offset"]
                self.assertIn(hit["excerpt"], texts[key][start:start + first["length"]])
            self.assertEqual(list(fetch(4000)), list(full))

    def test_unknown_controls_and_invalid_budgets_are_rejected(self):
        with sessions(ROWS[:1]) as (search, _):
            for options in [dict(context_type="agents"), dict(intent="session"),
                            dict(max_chars=True), dict(max_chars=255), dict(max_chars=16001)]:
                with self.subTest(options=options), self.assertRaises(ValueError):
                    search(TOPIC, **options)


if __name__ == "__main__":
    unittest.main()
