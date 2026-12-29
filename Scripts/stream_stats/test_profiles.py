"""Synthetic native-unit checks for source-specific counts."""

from __future__ import annotations

from unittest import TestCase

if __package__:
    from .profiles import extra
else:
    from profiles import extra


class ProfileTests(TestCase):
    def counts(self, kind, events):
        rows = extra(kind, events)
        self.assertEqual(len(rows), len({r["label"] for r in rows}))
        for r in rows:
            self.assertEqual(set(r), {"label", "hits", "total", "unit", "rule"})
            self.assertTrue(0 <= r["hits"] <= r["total"])
            self.assertNotIn("private_id", str(r))
            self.assertNotIn("private_text", str(r))
        return {r["label"]: (r["hits"], r["total"]) for r in rows}

    def test_empty(self):
        for kind in ("im", "agent", "document", "speech", "prompt"):
            self.assertEqual(set(self.counts(kind, []).values()), {(0, 0)})

    def test_im_orders_each_known_thread(self):
        result = self.counts("im", [
            (3, "private_id", "private_text", False), (1, "private_id", "", True),
            (2, "private_id", "", True), (1, "b", "", False),
            (4, "", "", False), (5, "", "", True),
        ])
        self.assertEqual(result["本人发出"], (3, 6))
        self.assertEqual(result["收发交替"], (1, 2))
        self.assertEqual(result["本人连发"], (1, 2))
        self.assertEqual(result["有收有发"], (1, 2))

    def test_agent_uses_only_user_input(self):
        result = self.counts("agent", [
            (3, "a", "再跑一次？再跑", True), (1, "a", "git diff src/a.py\npytest -q", True),
            (2, "a", "retry ./b.py", False), (4, "b", "https://example.com/docs", True),
            (5, "", "private_text", True),
        ])
        for label in ("路径写法", "代码文件后缀", "命令行写法", "重试字样"):
            self.assertEqual(result[label], (1, 4))
        self.assertEqual(result["多次输入"], (1, 2))
        self.assertEqual(result["后续带问号"], (1, 1))

    def test_document_counts_whole_bodies(self):
        result = self.counts("document", [
            (1, "a", "# A\n## B\n- bullet\n- bullet\nhttps://example.com", True),
            (2, "b", "# A \n## B\n~~~py\npass\n~~~", True),
            (3, "c", "# B\n## A\n~~~", True), (4, "d", "private_text", True),
            (5, "e", "# B\n## A\n- line", False),
        ])
        self.assertEqual(result["标题行"], (3, 4))
        self.assertEqual(result["重复标题序列"], (2, 3))
        for label in ("网页链接", "围栏代码块", "列表行"):
            self.assertEqual(result[label], (1, 4))

    def test_speech_and_prompt_keep_original_rows(self):
        result = self.counts("speech", [
            (1, "a", "嗯，嗯，但是但是", True), (2, "a", "嗯", True),
            (3, "a", "嗯", True), (4, "a", "啊啊，不过", False),
        ])
        self.assertEqual(result["相邻口头词重复"], (1, 3))
        self.assertEqual(result["转折字样"], (1, 3))
        prompt = self.counts("prompt", [(0, "a", "what??", True), (1, "a", "?", False)])
        self.assertEqual(prompt["带问号"], (1, 1))
        self.assertEqual(prompt["后续带问号"], (0, 0))
