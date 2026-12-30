"""Synthetic owner excerpts, local-only provenance and legacy timeline coverage."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from test_session_memory import item, msg, worker

timeline = worker.timeline


class TimelineCoverage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.db = worker.open_db(self.folder)
        self.addCleanup(self.db.close)

    def capture(self, *rows, enabled=True):
        worker.reconcile(
            self.db, rows, {}, "scope", "mock", lambda: True, for_timeline=enabled
        )

    def test_l1_eligible_turn_can_keep_a_safe_standalone_sentence(self):
        choice = "我决定先完成海岸摄影图册。"
        cases = (
            choice + "\n\n/Users/Shared/example/photos",
            choice + "后续资料在 https://example.test/gallery 。",
            choice + "\n```python\nprint('test')\n```",
            choice + "\n```python\n# example\nprint('test')\n```",
            "/Users/Shared/example/photos\n" + choice,
            choice + "再说一说这本书的计划。" * 120,
            "~~~\n我决定只保留虚构的代码内文。\n~~~\n" + choice,
        )
        for text in cases:
            with self.subTest(length=len(text)):
                obj = item([msg(1, text)])
                days, _, _ = worker.prepare(obj)
                self.assertEqual(days["2026-02-02"]["eligible"], 1)
                turn, = timeline.inputs(obj)
                self.assertEqual(turn[2], choice)
                self.assertIn(turn[2], text)
                self.assertTrue(worker.changes.candidates([turn], "摄影计划"))
                self.assertTrue(worker.project_paths.packets([turn], "", ""))

    def test_plain_owner_prose_preserves_its_original_wording(self):
        for text in (
            "我希望明年拍完图册（冬季之前）。",
            "我决定先完成图册；其他计划另议。",
            "我是想先把摄影的事情做好。",
            "I am planning our next album.",
        ):
            with self.subTest(text=text):
                turn, = timeline.inputs(item([msg(1, text)]))
                self.assertEqual(turn[2], text)

    def test_no_leaks_from_owner_sentences_or_machine_content(self):
        cases = (
            "我决定将照片保存在 ./drafts/image.png",
            r"请查看 C:\drafts\image.png 中的照片",
            "请查看／tmp／drafts 里面的资料",
            "请把照片放在 example.test 上。",
            "请读取图册.pdf 中的文字。",
            "我希望把文件放到 .env",
            "我决定先执行 git checkout main",
            "我决定执行 rm -rf 这条命令。",
            "我想看看 `call()` 的结果。",
            "请重试 SELECT name FROM records",
            "请改为 contact = 'fictional'",
            "我决定测试一下 123456。",
            "我的姓名是李小样，电话是12345。",
            "My name is Pat Example.",
            "I am Pat Example.",
            "我想把密\u200b码发给你。",
            "编码是 1  2  3  4  5  6  7  8。",
            "我叫小样，想学习摄影。",
            "我决定只用这个邮箱 fake@example.test",
            "我希望用这个私钥 " + "文" * 100,
            "我决定今天开始" + "学习" * 41 + "，验证码在这里。",
            "我决定今天开始" + "学习" * 41 + "，位置在 /tmp/test。",
            "Automation: 任务\n我决定先完成海岸摄影图册。\n/tmp/test",
            "Message Type: TASK\n我决定先完成海岸摄影图册。",
            "以下是引用\n> 我决定先完成海岸摄影图册。",
            "```example\n我决定先完成海岸摄影图册。",
            "~~~\n我决定先完成海岸摄影图册。\n~~~",
        )
        for text in cases:
            with self.subTest(text=text):
                turn, = timeline.inputs(item([msg(1, text)]))
                self.assertEqual(turn[2], "")
                self.assertEqual(timeline.excerpt(text, 66), "")

    def test_no_attribution_from_ambiguous_roles_attachments_or_withdrawn_turns(self):
        split = msg(5, "第一块")
        split["content"].append(dict(type="text", text="第二块"))
        attachment = msg(6, "[图片]")
        attachment["content"].append(dict(type="image", description="我决定分享内容。"))
        private = msg(7, "撤回的内容。")
        private["content"][0]["withheld"] = True
        obj = item([
            msg(1, "只做摘要。", "assistant"),
            msg(2, "请先完成图册。"), msg(2, "另一份文本。"),
            msg(3, "# AGENTS.md instructions\n我决定先完成海岸摄影图册。"),
            private, split, attachment,
        ])
        self.capture(obj)
        self.assertEqual(
            [row[1:] for row in timeline.inputs(obj)], [["U5", ""], ["U6", ""]]
        )
        result = timeline.coverage(self.db)
        self.assertEqual(result["reasons"], {"authorship": 2})
        self.assertEqual(result["sessions_without_snippets"], 1)

    def test_coverage_before_model_completion_is_scoped_and_has_no_content(self):
        choice = "我决定先完成海岸摄影图册。"
        visible = item([
            msg(1, choice + "\n/Users/Shared/example/photos"),
            msg(2, "请看 /tmp/example 里面的内容"),
            msg(3, "凭据是密码。"),
            msg(4, "print('example')"),
            msg(5, "我的姓名是李小样。"),
        ], key="public-session")
        other = item([msg(1, "另一段对话。")], key="another-session")
        self.capture(visible, other)
        result = timeline.coverage(self.db, {"public-session"})
        self.assertEqual(result["sessions"], 1)
        self.assertEqual(result["user_turns"], 5)
        self.assertEqual(result["snippets"], 1)
        self.assertEqual(result["recovered"], 1)
        self.assertEqual(result["sessions_with_snippets"], 1)
        self.assertEqual(result["sessions_without_snippets"], 0)
        self.assertEqual(result["reasons"], {"path": 1, "sensitive": 1, "code": 1, "identity": 1})
        self.assertNotIn("public-session", json.dumps(result))
        self.assertNotIn("example", json.dumps(result))
        self.assertNotIn("摄影", json.dumps(result, ensure_ascii=False))
        self.assertEqual(timeline.coverage(self.db, set())["sessions"], 0)
        self.assertEqual(timeline.coverage(self.db)["snippets"], 2)

    def test_native_pointers_are_private_versioned_and_follow_turn_order(self):
        owner = msg(9, "我决定先完成海岸摄影图册。", day=3)
        owner["at"] = "2026-02-03T00:00:00.123Z"
        reply = msg(1, "知道了。", "assistant")
        prior = msg(5, "我想先比较几个拍摄地点。")
        obj = item([reply, owner, owner, prior])
        self.capture(obj)
        pointers, = self.db.execute("select pointers from timeline_coverage").fetchone()
        self.assertEqual(json.loads(pointers), {
            "U2": [owner["at"], "m9"], "U4": [prior["at"], "m5"]
        })
        destination = self.folder / "timeline.js"
        timeline.publish(self.db, destination, "scope", [], worker.lookup, lambda: True)
        export = destination.read_text()
        for private in ("m9", ".123Z", "pointers", "reasons"):
            self.assertNotIn(private, export)
        self.capture(item([prior], version=2))
        version, pointers = self.db.execute("select version,pointers from timeline_coverage").fetchone()
        self.assertEqual(version, 2)
        self.assertEqual(json.loads(pointers), {"U1": [prior["at"], "m5"]})
        self.db.execute("delete from timeline_inputs")
        self.assertFalse(self.db.execute("select 1 from timeline_coverage").fetchone())
        self.assertEqual(timeline.coverage(self.db)["missing"], 1)

    def test_legacy_rows_are_read_only_never_scheduled_for_replay(self):
        obj = item([msg(1, "我决定先完成海岸摄影图册。\n/Users/Shared/example/photos")])
        self.capture(obj, enabled=False)
        turns = '[["2026-02-02 08:00:00","U1",""]]'
        with self.db:
            self.db.execute("insert into timeline_inputs values('a',1,1,?)", (turns,))
        self.db.execute("pragma query_only=on")
        self.assertEqual(timeline.missing(self.db), {})
        result = timeline.coverage(self.db)
        self.assertEqual(result["reasons"], {"legacy_unknown": 1})
        self.assertEqual(result["sessions_without_snippets"], 1)
        self.assertEqual(result["user_turns"], 1)
        self.assertEqual(result["snippets"], 0)
        self.assertEqual(self.db.execute("select data from timeline_inputs").fetchone()[0], turns)
