"""Offline fixtures only. Do not open any user directory from this suite."""
from pathlib import Path
import sqlite3
import tempfile
import unittest

import lessons
import libraries
import research
from signals import clean_markdown, directed_cues, near_groups
import team


class ProbeChecks(unittest.TestCase):
    def test_opaque_catalog_and_scope(self):
        db = sqlite3.connect(":memory:")
        db.executescript("""
        create table eligible(id,stored,modified,version,retry,space,listed);
        create table tracked(id,kind);
        insert into tracked values(1,'team'), (2,'personal');
        insert into eligible values('allowed',1,1,'legacy',0,1,1), ('unlisted',1,1,'x',0,1,0),
            ('personal',1,1,'x',0,2,1), ('removed',1,1,'x',0,3,1);
        """)
        self.assertEqual(list(team.catalog(db).values()), [(1,1,"legacy",0)])
        db.close()

    def test_read_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test.db"
            sqlite3.connect(path).close()
            conn = team.read_only(path)
            with self.assertRaises(sqlite3.OperationalError):
                conn.execute("CREATE TABLE test(id)")
            conn.close()

    def test_code_is_not_run(self):
        self.assertRaises(ValueError, lessons.literal, "const lesson: Lesson = {title: run()}; export default lesson;")
        item = lessons.literal('const lesson: Lesson = {id:"x", title:"a, b: c",}; export default lesson;')
        self.assertEqual(item["title"], "a, b: c")

    def test_story_and_bridge_have_different_roles(self):
        rows = lessons.sections(dict(why=["处理冲突"], layers=[], caseStudy=dict(
            story=["一个古人"], moves=["拆解"], mirror="现实启示")))
        self.assertEqual([role for role, _ in rows], ["principle", "story", "bridge", "bridge"])

    def test_context_never_crosses_lesson(self):
        r = lessons.contextual([("x","story","a"),("y","principle","b")],
                               [{"story":1},{"principle":1}])
        self.assertEqual(r["accuracy"], 1)

    def test_relations(self):
        matches = libraries.local_links([Path("x.md"),Path("y.md"),Path("b/y.md"),Path("z.md")],
                                        ["[[y]] [test](z.md#ref) [[x]]", "", "", ""])
        self.assertEqual(dict(matches), {0:{3}})

    def test_negation_overrides_match(self):
        for s in ["我们没有决定采用新的接口", "假设已决定采用计划", "团队已决定采用甲吗？",
                  "团队暂未决定采用甲", "> 已决定采用新的方案", "原决议：选择乙，已经撤销"]:
            self.assertNotIn("decision_candidate", [role for _, role in directed_cues(s)], s)
        self.assertEqual(directed_cues("最终决定采用丙。"), [(1,"decision_candidate")])

    def test_repeated_ids_preserve_conflicts(self):
        sample = "| E123 | A | 待跑 | — |\n| E123 | B | 完成 | 结论作废 |\n## E123 最终结果"
        result = research.ledger(sample)
        self.assertEqual(result["status_review"], ["E123"])
        self.assertEqual(result["rows"], 2)
        self.assertEqual(result["negative_or_retracted"], ["E123"])

    def test_joint_identifiers(self):
        result = research.ledger("| E010+E011 | A | 已完成 | — |")
        self.assertEqual((result["rows"], result["ids"]), (1, 2))

    def test_previews(self):
        self.assertEqual(libraries.preview("一段原话", 6), "一段原话")
        s = "摘要文字" * 30 + "\n## 一个定义\n" + "正文。" * 60
        self.assertLessEqual(len(libraries.preview(s, 60).replace("\n","")), 60)
        self.assertNotIn("example.com", clean_markdown("链接 [说明](https://example.com)"))

    def test_near_duplicates_stay_together(self):
        group, pairs = near_groups(["示例甲乙丙", "示例甲乙丙", "无关内容"])
        self.assertEqual(group[0],group[1])
        self.assertNotEqual(group[0],group[2])
        self.assertEqual(pairs, 1)


if __name__ == "__main__":
    unittest.main()
