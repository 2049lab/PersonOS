"""Synthetic contexts only. Real tokenizer checks need requirements-nlp.txt."""
from __future__ import annotations

import copy
import json
import sys
import unittest
from importlib import metadata
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lexical_baseline as lexical
from measure import hits


def installed():
    try:
        return metadata.version("jieba") == "0.42.1"
    except metadata.PackageNotFoundError:
        return False


def sample(texts, *terms):
    words = {term: {"n": 42} for term in terms}
    summary = lexical.annotate([("2025-01-01", "private", text) for text in texts], words, hits)
    return summary, words


class LexicalTests(unittest.TestCase):
    def test_missing_backend_never_changes_existing_features(self):
        with patch.object(lexical, "_backend", return_value=None):
            summary, words = sample(["如果晴天"], "如果", "word")
        self.assertFalse(summary["enabled"])
        self.assertEqual(summary["eligible"], 1)
        for info in words.values():
            self.assertEqual(info, {"n": 42, "nlp": dict(samples=0, matches=0, tags={}, state="不足", idf=None)})

    def test_state_uses_all_sampled_contexts(self):
        self.assertEqual(lexical._state(3, {"n": 3}), "不足")
        self.assertEqual(lexical._state(4, {"n": 2, "vn": 1}), "实词")
        self.assertEqual(lexical._state(4, {"c": 2, "p": 1}), "功能词")
        self.assertEqual(lexical._state(4, {"n": 2}), "混合")
        self.assertEqual(lexical._state(4, {"n": 1}), "片段")
        self.assertEqual(lexical._state(4, {"x": 4}), "混合")

    @unittest.skipUnless(installed(), "optional jieba is not installed")
    def test_builtin_idf_exact_offsets_and_english_exclusion(self):
        texts = [f"第{i}天，如果下雨，就去会议室讨论项目。" for i in range(8)]
        summary, words = sample(texts, "如果", "会议室", "会议", "office", "龘淼曌")
        self.assertTrue(summary["enabled"])
        self.assertEqual((summary["eligible"], summary["checked"]), (4, 3))
        self.assertEqual(words["如果"]["nlp"]["state"], "功能词")
        self.assertEqual(words["会议室"]["nlp"]["state"], "实词")
        self.assertAlmostEqual(words["会议室"]["nlp"]["idf"], 8.29487558568)
        self.assertEqual(words["会议"]["nlp"]["state"], "片段")
        self.assertEqual(words["会议"]["nlp"]["matches"], 0)
        self.assertIsNone(words["龘淼曌"]["nlp"]["idf"])
        self.assertIsNone(words["office"]["nlp"]["idf"])
        self.assertNotIn("private", json.dumps([summary, words]))
        self.assertNotIn("下雨", json.dumps([summary, words], ensure_ascii=False))

    @unittest.skipUnless(installed(), "optional jieba is not installed")
    def test_order_replays_windows_and_first_occurrence(self):
        texts = [f"场次{i}，会议室，会议。" for i in range(36)]
        first, words = sample(texts * 3, "会议", "会议室")
        again, reversed_words = sample(reversed(texts), "会议室", "会议")
        self.assertEqual((first, words), (again, reversed_words))
        self.assertEqual(words["会议"]["nlp"]["samples"], 12)
        self.assertEqual(words["会议"]["nlp"]["matches"], 0)
        _, repeated = sample([str(i) + "甲"*30 + "，会议室。" for i in range(20)], "会议室")
        self.assertEqual(repeated["会议室"]["nlp"]["samples"], 1)
        mixed = ["甲，会议。", "乙，会议。", "丙，会议室。", "丁，会议室。"]
        original = copy.deepcopy(mixed)
        _, words = sample(mixed, "会议")
        self.assertEqual(words["会议"]["nlp"]["state"], "混合")
        self.assertEqual(mixed, original)


if __name__ == "__main__":
    unittest.main()
