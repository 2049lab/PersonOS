"""Exercise the real Kristal registration, permissions and provenance offline."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import knowledge
import knowledge_legacy as legacy


def fixture(name="distance", title="Distance"):
    return dict(schemaVersion=2, id=name, title=title, definition="Length of a path.",
                takeaway="Length is nonnegative.", principle="Add the distances.",
                example="Two unit segments give two.", limitations="Use the same unit.",
                aliases=["path length"], sources=[{"label": "Example"}])


class Cards(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "cards.jsonl"
        self.home = Path(tmp.name) / "store"

    def write(self, rows):
        self.path.write_text("".join(json.dumps(row) + "\n" for row in rows))
        return knowledge.publish(self.home, self.path)

    def test_document_purpose_survives_both_import_formats(self):
        pointer = self.write([fixture(), dict(id="arc", title="Arc", content="Part of a circle.")])
        with knowledge.open_store(self.home / pointer["folder"], 2) as k:
            items = k.items("local", owner_app_ids=["personos"])["items"]
            formats = {"knowledge-arc": "knowledge-markdown-v1", "knowledge-distance": "knowledge-card-v2"}
            self.assertEqual({item["external_id"] for item in items}, set(formats))
            for item in items:
                self.assertEqual((item["kind"], item["subtype"], item["visibility"]), ("document", "doc", "app"))
                self.assertEqual(item["metadata"]["format"], formats[item["external_id"]])
                self.assertEqual(item["metadata"].get("purpose"), "knowledge_base")

    def test_minimal_markdown(self):
        one = dict(title="Motion", content="Movement.\n\n## Speed\n\n**Ratio** $d/t$.")
        two = dict(id="arc", title="Arc", aliases=["curve"], content="Part of a circle.")
        pointer = self.write([one,two])
        rows = knowledge.list_cards(self.home)
        self.assertEqual(rows[0]["content"], one["content"])
        self.assertEqual(rows[1], two)
        self.assertEqual(len(rows[0]["id"]), 32)
        with knowledge.open_store(self.home / pointer["folder"], 2) as k:
            hit, = k.context("local", query="curve", memory_types=["knowledge"])["sections"][0]["memories"]
            self.assertEqual(hit["data"], dict(id="arc", title="Arc", aliases=["curve"]))
            self.assertEqual(hit["content"], two["content"])
        for row in (dict(one, content=" "), dict(one, greeks=[]), dict(one, aliases=[3])):
            with self.assertRaises(ValueError):
                self.write([row])
        self.assertEqual(knowledge.list_cards(self.home),rows)

    def test_legacy_sections(self):
        row = dict(fixture(), parts=[dict(name="Component", role="A useful role.")],
                   greeks=[["Sensitivity", "The original explanation."]],
                   execution="Handle the edge case.", chartLessons=[])
        self.write([row])
        card, = knowledge.list_cards(self.home)
        self.assertEqual(set(card), {"id","title","aliases","content"})
        for value in ("A useful role.", "The original explanation.", "Handle the edge case."):
            self.assertIn(value, card["content"])

    def test_local_references_and_merge_from_an_older_edition(self):
        from unittest.mock import patch
        import knowledge_libraries as books
        row = dict(fixture(), sources=[dict(file="notes/one two.md")],
                   implementations=[dict(name="Rounding", method="Nearest unit.", revision="v1")])
        previous = legacy.markdown(row, archived=True)
        self.assertIn("personos-source://qpp/notes/one%20two.md", previous)
        self.assertIn("QPP · v1", previous)
        with patch.object(legacy, "markdown", return_value=previous):
            self.write([row])
        books.save_topics(self.home, knowledge.list_cards(self.home), {"distance": ("Geometry", [])},
                          figures={"distance": {"example.png": "data:image/png;base64,QQ=="}})
        self.path.write_text(json.dumps(dict(id="arc", title="Arc", content="Curve.")))
        plan = knowledge.plan_import(self.home, self.path)
        self.assertEqual((plan["added"], plan["updates"]), (1, []))
        knowledge.merge_import(self.home, self.path, plan["token"])
        card, other = knowledge.list_cards(self.home)
        self.assertIn("personos-source://local/notes/one%20two.md", card["content"])
        self.assertIn("版本 · v1", card["content"])
        self.assertEqual((card["id"], other["id"]), ("distance", "arc"))
        view = books.request(self.home, {"action": "library_view"})
        self.assertEqual(view["catalog"][0]["topic"], "Geometry")
        self.assertIn("example.png", json.loads(view["cardJSON"])[0]["view"]["figures"])
        self.write([dict(row, title="New title")])
        self.assertNotEqual(books.request(self.home, {"action": "library_view"})["catalog"][0]["topic"], "Geometry")

    def test_upgrade_original_and_rollback(self):
        source = fixture()
        before = self.write([source])
        manifest = self.home / "knowledge.json"
        before.pop("format")
        manifest.write_text(json.dumps(before))
        after = self.write([source])
        self.assertNotEqual(after["folder"], before["folder"])
        backup = self.home / ("previous-" + before["folder"] + ".json")
        self.assertEqual(json.loads(backup.read_bytes()), before)
        self.assertTrue((self.home / before["folder"] / "kristal.db").exists())
        self.assertEqual(after, self.write([source]))

    def test_specific_recall(self):
        row = dict(fixture(), implementations=[dict(name="ManhattanDistance", method="Add absolute differences.",
                                                     sources=[dict(title="Geometry")])],
                   variants=[dict(title="Arc length", definition="Distance on the curve.")])
        self.write([row])
        for term, detail in (("如何计算 ManhattanDistance？", "Add absolute differences."),
                             ("Explain arc length", "Distance on the curve.")):
            hit, = knowledge.lookup(self.home, term)
            self.assertIn(detail, hit["text"])
            self.assertEqual(hit["id"], row["id"])
        self.assertFalse(knowledge.lookup(self.home, "OtherManhattanDistance"))
        self.assertNotIn("absolute differences", knowledge.lookup(self.home, "Distance")[0]["text"])

    def test_same_name_does_not_override_definition(self):
        row = dict(fixture(), implementations=[dict(name="Distance", method="Custom rounding.")])
        self.write([row])
        self.assertNotIn("Custom rounding", knowledge.lookup(self.home, "Distance")[0]["text"])
        self.assertIn("Custom rounding", knowledge.lookup(self.home, "Distance 源码")[0]["text"])

    def test_reject_broken_extensions(self):
        for extra in [dict(variants=[dict(title="Arc", math=[["arc", "r t"]])]),
                      dict(implementations=[{}]), dict(sources=[{}]), dict(aliases=[None])]:
            with self.subTest(keys=list(extra)), self.assertRaises(ValueError):
                knowledge.read_source(json.dumps(dict(fixture(), **extra)).encode())

    def test_find_short_topics_in_longer_titles_and_questions(self):
        self.write([
            dict(id="a", title="写租赁合同之前检查哪些项目", content="A", aliases=["租房合同"]),
            dict(id="b", title="怎样整理验收清单", content="B"),
            dict(id="c", title="检查月租", content="C", aliases=["合同"]),
            dict(id="d", title="快递到站和签收", content="D"),
            dict(id="0", title="业务范围调整后核查验收清单的版本", content="E"),
        ])
        def ids(text):
            return [x["id"] for x in knowledge.lookup(self.home, text)]
        self.assertEqual(ids("租赁合同")[0], "a")
        self.assertCountEqual(ids("我想写一份租赁合同和验收清单")[:2], ["a", "b"])
        self.assertEqual(ids("到站")[0], "d")
        self.assertEqual(ids("租房合同")[0], "a")
        self.assertEqual(ids("验收清单")[0], "b")
        self.assertEqual(ids("明天的天气"), [])

    def test_unmodified_title_wins_over_abbreviation(self):
        self.write([dict(id="a", title="测试名称策略", content="A"),
                    dict(id="b", title="测试名称", content="B")])
        self.assertEqual(knowledge.lookup(self.home, "测试名称")[0]["id"], "b")

    def test_reranking_keeps_the_title_when_only_another_body_repeats_it(self):
        self.write([dict(id="a", title="渠道留存分析", content="参见同期留存分析。"),
                    dict(id="b", title="同期留存分析", content="按注册日期分组。")])
        self.assertEqual(knowledge.lookup(self.home, "同期留存分析")[0]["id"], "b")

    def test_cooccurring_terms_beat_a_short_title_fragment(self):
        self.write([dict(id="a", title="核算购物车份额", content="商品详情页。"),
                    dict(id="b", title="弃购提醒", content="发送返回购物车的链接，已下单则退出。"),
                    dict(id="c", title="其他案例", content="购物车。\n\n另一节讲下单。")])
        hits = knowledge.lookup(self.home, "放进购物车但没下单，怎么跟进")
        self.assertEqual(hits[0]["id"], "b")
        self.assertNotIn("c", [hit["id"] for hit in hits])
        self.assertEqual(knowledge.lookup(self.home, "核算购物车份额")[0]["id"], "a")
        self.assertEqual(knowledge.lookup(self.home, "帮我查一下弃购")[0]["id"], "b")

    def test_general_question_words_do_not_supply_passage_evidence(self):
        self.write([dict(id="a", title="回复进度", content="客户可能一直不知道由谁处理。")])
        self.assertEqual(knowledge.lookup(self.home, "客户一直不付款，怎么办"), [])

    def test_body_hit_reaches_short_chat_excerpt(self):
        self.write([dict(id="long", title="Example", content="口径。"*900 + "\n\n核对交付登记簿。")])
        hit, = knowledge.lookup(self.home, "交付登记簿")
        self.assertIn("交付登记簿", hit["text"][:1600])

    def test_phone_page(self):
        self.assertEqual(knowledge.phone_page(self.home, "", 0, 5), [])
        first = fixture()
        second = dict(id="step", title="Step", content="A distance of one metre.", aliases=["footstep"])
        self.write([first, second])
        page = knowledge.phone_page(self.home, "DISTANCE", 1, 1)
        self.assertEqual([r["id"] for r in page], ["step"])
        self.assertEqual(set(page[0]), {"id", "title", "content", "created"})
        self.assertAlmostEqual(page[0]["created"], self.path.stat().st_mtime, places=2)
        self.assertEqual(knowledge.phone_page(self.home, "footstep", 0, 5), page)
        self.assertEqual(knowledge.phone_page(self.home, "metre", 0, 5), page)
        self.assertEqual(knowledge.phone_page(self.home, "DISTANCE", 2, 1), [])
        self.write([first])
        self.assertEqual(knowledge.phone_page(self.home, "footstep", 0, 5), [])

    def test_lifecycle(self):
        a = fixture()
        b = dict(fixture("speed", "Speed"), aliases=["velocity"], notation="d is length, t is time.",
                 math=[["speed", r"\frac{d}{t}"]], reading="Double t to halve speed at fixed d.")
        rows = [a, b]
        pointer = self.write(rows)
        self.assertEqual(pointer, self.write(rows))
        self.assertEqual(knowledge.list_cards(self.home), [knowledge.as_card(row) for row in rows])
        with knowledge.open_store(self.home / pointer["folder"], 2) as k:
            self.assertIn("knowledge", [m["memory_type"] for m in k.memory_types()["memory_types"]])
            got = k.context("local", query="velocity", memory_types=["knowledge"], include_segments=True)
            hits = got["sections"][0]["memories"]
            self.assertEqual(len(hits), 1)
            self.assertEqual(hits[0]["data"], dict(id="speed", title="Speed", aliases=["velocity"]))
            self.assertEqual(hits[0]["content"], knowledge.as_card(b)["content"])
            self.assertIn(b["math"][0][1], hits[0]["content"])
            self.assertEqual(hits[0]["sources"][0]["segment_id"], got["segments"][0]["segment_id"])
            self.assertEqual(len(hits[0]["sources"][0]["items"]), 1)
            segment, = k.get_segments("local", [hits[0]["sources"][0]["segment_id"]])["segments"]
            source, = segment["sources"]
            self.assertEqual(source["item_id"], hits[0]["sources"][0]["items"][0]["item_id"])
            doc = k.item("local", source["item_id"])["item"]
            self.assertEqual(doc["external_id"], "knowledge-speed")
            self.assertEqual(doc["payload"]["content"][1]["data"]["card"], b)
            self.assertIn(b["math"][0][1], doc["payload"]["content"][0]["text"])
            self.assertEqual(segment["entries"][0]["content"][1]["data"], hits[0]["data"])
            self.assertEqual(segment["text"], hits[0]["content"])
            self.assertFalse(k.context("other", query="velocity", memory_types=["knowledge"])["sections"][0]["memories"])
            self.assertFalse(k.context("local", query="unknown", memory_types=["knowledge"])["sections"][0]["memories"])
            self.assertFalse(k.app("other").context("local", query="velocity", memory_types=["knowledge"])["sections"][0]["memories"])
        self.assertEqual(knowledge.lookup(self.home, "velocity")[0]["title"], "Speed")
        for invalid in ([], [a,a], [dict(b, math=[["a"]])], [dict(b, notation="")]):
            with self.assertRaises(ValueError):
                self.write(invalid)
            self.assertEqual(knowledge.list_cards(self.home), [knowledge.as_card(row) for row in rows])
        self.write([dict(a, title="Distance revised")])
        self.assertEqual([row["title"] for row in knowledge.list_cards(self.home)], ["Distance revised"])
        self.assertEqual(knowledge.lookup(self.home, "velocity"), [])


if __name__ == "__main__":
    unittest.main()
