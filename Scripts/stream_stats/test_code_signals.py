"""Fictional prompts only. Verify that no observed string becomes a report label."""
from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from code_signals import mine


class CodeSignals(unittest.TestCase):
    def signals(self, *texts):
        rows = [(i, "s", text, True) for i, text in enumerate(texts)]
        return {s["label"]: s["n"] for s in mine(rows, rows)["signals"]}

    def test_standalone_tokens_are_not_file_suffixes(self):
        self.assertEqual(self.signals("用 MD，保留 md。", "转成 Markdown", "查看 README.MD 和 docs/笔记.md",
                                      "草稿.markdown:10", "用 x.mdx 和 y.mdown"),
                         {".md": 1, ".markdown": 1, ".mdx": 1, ".mdown": 1, "相对路径": 1})
        self.assertEqual(self.signals("只有 .md 和 .markdown", "cmd AMD md5 _md md-a md.md.bak",
                                      "文档.md_backup 例.md2 类型.markdownx", "user@example.md"), {})

    def test_fence_language_is_not_a_file_suffix(self):
        self.assertEqual(self.signals("示例\n~~~python\nx\n~~~\n~~~ MD\nx\n~~~~",
                                      "示例\n\x60\x60\x60markdown\n# title\n\x60\x60\x60",
                                      "示例\n~~~md\nx", "~~~mdx\nx\n~~~"),
                         {"围栏代码块": 3})

    def test_urls_are_not_local_paths_and_do_not_consume_neighboring_files(self):
        self.assertEqual(self.signals("www.example.org/x.md?q=md", "https://example.org/a.markdown",
                                      "[网页](https://example.org/x.md)，另有 notes.swift",
                                      "https://example.org/x.md，文件.md"),
                         {"网页链接": 4, ".swift": 1, ".md": 1})
        self.assertEqual(self.signals("ftp://example.org/x.md file:///path/name.md",
                                      "请查 /tmp/index.md/config", "使用 ~/md/notes.txt"),
                         {"绝对路径": 1, "主目录路径": 1})

    def test_structural_scope_is_after_the_agent_filter(self):
        from local_inputs import _messages
        raw = {}
        examples = ["/tmp/docs/private.md", "请检查 /tmp/docs/private.md", "https://example.org/x.md"]
        records = [(i, "Codex", "room", "2026-01-01T00:00:00Z", None, text, True)
                   for i, text in enumerate(examples)]
        cleaned = [event for _, event in _messages(records, raw)]
        report = mine(raw["Codex"], cleaned)
        self.assertEqual(report["n"], 1)
        self.assertEqual({s["label"] for s in report["signals"]}, {".md", "绝对路径"})

    def test_count_once_per_input_and_once_per_room(self):
        rows = [(1, "hidden-room", "git status\ngit diff a.py a.py", True),
                (2, "hidden-room", "$ git show b.PY", True),
                (3, "elsewhere", "git log", True),
                (4, "elsewhere", "c.py", True),
                (5, "hidden-room", "npm start", False)]
        result = mine(rows, rows[::-1])
        self.assertEqual((result["n"], result["rooms"]), (4, 2))
        counts = {s["label"]: (s["n"], s["rooms"]) for s in result["signals"]}
        self.assertEqual(counts, {"git": (3, 2), ".py": (3, 2)})
        self.assertEqual(result["pairs"], [{"a": ".py", "b": "git", "n": 2, "rooms": 1}])
        self.assertEqual(result, mine(rows[::-1], rows))

    def test_link_queries_and_unknown_names_are_not_exported(self):
        raw = [(1, "hidden-room", "请检查 https://private.invalid/person/project.py?token=opaque", True),
               (2, "hidden-room", "customcommand x.unlisted\nnotgit status\nrun git status?", True)]
        cleaned = [(1, "hidden-room", "请检查", True), raw[1]]
        result = mine(raw, cleaned)
        self.assertEqual(result["questions"], {"before": 2, "after": 1})
        self.assertEqual([s["label"] for s in result["signals"]], ["网页链接"])
        serialized = json.dumps(result)
        for token in ("private", "opaque", "hidden-room", "project", "customcommand", "unlisted"):
            self.assertNotIn(token, serialized)

    def test_paired_fence_paths_errors_and_no_unrequested_values(self):
        raw = [(1, "room", "~~~private\npytest ./src/hidden.py\n~~~~\nTypeError: secret", True),
               (2, "room", "参见 /private/hidden.swift:23:1: error: secret", True),
               (3, "room", "HTTP/1.1 503\n~~~partial\nbody", True)]
        result = mine(raw, raw)
        self.assertEqual({s["kind"] for s in result["signals"]}, {"结构", "文件后缀", "命令行", "错误格式"})
        counts = {s["label"]: s["n"] for s in result["signals"]}
        self.assertEqual([counts[s] for s in ("围栏代码块", "相对路径", "绝对路径", "异常类型", "HTTP 错误状态")],
                         [1, 1, 1, 1, 1])
        self.assertNotIn("hidden", json.dumps(result))
        self.assertNotIn("TypeError", json.dumps(result))

    def test_empty_and_unmatched_samples(self):
        self.assertEqual(mine([], []), dict(n=0, rooms=0, signals=[], pairs=[], questions=dict(before=0, after=0)))
        row = (1, "room", "message", True)
        for wrong in ([], [row, row], [(2, "room", "x", True)], [(1, "different", "x", True)]):
            with self.assertRaises(ValueError):
                mine([row], wrong)

    def test_path_and_command_boundaries(self):
        rows = [(1, "s", "HTTP/1.1 429\n2026/04/12\nnotes.py.bak", True),
                (2, "s", "$ python3 ~/work/示例.py", True),
                (3, "s", r"C:\private\file.swift", True),
                (4, "s", "请查看 src/user.tsx 和 ./main.ts", True)]
        result = mine(rows, rows)
        self.assertEqual({s["label"]: s["n"] for s in result["signals"]},
                         {name: 1 for name in ("HTTP 错误状态", "主目录路径", "绝对路径", "相对路径",
                                               ".py", ".swift", ".tsx", ".ts", "python3")})


if __name__ == "__main__":
    unittest.main()
