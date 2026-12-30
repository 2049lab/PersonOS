"""Question retrieval must return verbatim spans and preserve literal searches."""
import sys
from datetime import datetime
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from local_passages import LiteralMemory, PassageQuery


class Questions(unittest.TestCase):
    def test_natural_question_finds_literal_evidence(self):
        query = PassageQuery("谁记得竹影手册的装订方式是什么？")
        text = "会议记录。竹影手册改用锁线装订，沿用上次封面。"
        match = query.locate(text)
        self.assertTrue(match)
        self.assertIn("装订", text[match[1]:match[2]])
        self.assertIsNone(query.locate("谁记得上次的记录是什么？"))
        self.assertGreater(query.locate(query.term)[0], match[0])

    def test_heading_supports_a_body_span_without_inventing_an_anchor(self):
        q = PassageQuery("周苓提到的住宿安排在哪里？")
        body = "周苓建议先到前厅报到。"
        self.assertIsNone(q.locate(body))
        _, start, end = q.locate(body, "住宿方案")
        self.assertEqual(body[start:end], "周苓")
        self.assertIsNone(q.locate("前厅报到。", "周苓住宿"))
        self.assertIsNone(PassageQuery("H13 的设备去哪儿了？").locate("设备存放在仓库。", "H13"))

    def test_parallel_project_names_do_not_require_both_in_one_record(self):
        q = PassageQuery("Aster 和 Lumen 的安装日期分别是哪天？")
        self.assertTrue(q.locate("Aster 安装日期为周三。"))
        self.assertTrue(q.locate("安装日期为周二。", "Lumen"))
        self.assertIsNone(q.locate("AsterPlus 安装日期为周四。"))

    def test_codes_and_keyword_searches(self):
        query = PassageQuery("P19 的设备进场时间是哪天？")
        self.assertTrue(query.locate("P19 设备明早进场"))
        self.assertIsNone(query.locate("P190 设备明早进场"))
        self.assertIsNone(query.locate("P19" + "。" * 240 + "设备明早进场"))
        self.assertIsNone(PassageQuery("设备进场 核验").locate("设备明早进场"))
        self.assertIsNone(PassageQuery("怎么回事？").locate("这件事还没弄清楚"))
        self.assertIsNone(PassageQuery("去哪儿？").locate("去那里"))

    def test_rank_before_truncation_and_enforce_revision(self):
        docs = ["竹影手册确认锁线装订"] + ["竹影手册调整了页码"] * 30
        reader = LiteralMemory()
        scope = {str(i): "r" for i in range(len(docs))}
        reader.prepare(scope, dict.fromkeys(scope, 1), lambda _: None, originals=scope,
                       load_originals=lambda ids: [dict(item=i, at=datetime.fromtimestamp(int(i)+1),
                            version=1, order=i, chunks=[docs[int(i)]]) for i in ids])
        term = "竹影手册确定用什么装订？"
        def top():
            return [h.item for h in reader.context(term, allowed=scope, limit=1, query=PassageQuery(term))]
        self.assertEqual(top(), ["0"])
        scope["0"] = "changed"
        self.assertNotIn("0", top())


if __name__ == "__main__":
    unittest.main()
