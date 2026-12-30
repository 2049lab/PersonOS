"""Offline TiMem replay and the optional Mac lexical helper."""

from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Mac/Kristal"))
from owner_terms import annotate
from timem_directions import directions, observe


class Directions(unittest.TestCase):
    def test_independent_clocks(self):
        statements = [
            ("2024-06-01", "今年我想完成 Aurora 的路线图，为了方便家人找到湖边。"),
            ("2025-01-01", "今年我想完成 Aurora 的路线图。"),
            ("2025-02-04", "本周我想为 Aurora 拍几张照片。"),
            ("2025-02-05", "我决定暂停 Aurora，继续维护 Linden。"),
        ]
        events = [
            e for day, quote in statements
            for e in observe(day, "Notes", dict(id="m", at=day+"T12:00:00+08:00", text=quote))
        ]
        self.assertEqual(directions(events)[0]["state"], "提到暂停")
        self.assertEqual(directions(events[:3])[0]["state"], "表达意向")
        self.assertFalse(any(g["title"] == "Linden" for g in directions(events, "Linden")))
        goals = directions(events[:3], intentions_only=True)
        self.assertEqual(len(goals), 3)
        self.assertEqual(sorted(g["count"] for g in goals), [1, 2, 2])
        self.assertTrue(any("方便家人" in s["purpose"] for g in goals for s in g["stages"]))
        self.assertEqual(directions(events[::-1]), directions(events+events))

    def test_reported_or_uncertain(self):
        for text in (
            "我不是为了赚钱才做 Aurora。", "老板让我准备一个 Aurora 的演示稿。",
            "同事说：我决定暂停 Aurora。", "请润色文案：\n我想做 Aurora。",
            "我想做 Aurora 吗？", "我想给 Aurora 设密码。", "I never shipped Aurora.",
        ):
            with self.subTest(text=text):
                turn = dict(id="m", at="2024-01-02T03:04:05Z", text=text)
                self.assertFalse(directions(observe("source", "Notes", turn)))

    def test_owner_terms_large_bidirectional_batch(self):
        # Exceed a Darwin pipe in both directions. The real helper emits a row
        # for each input line before it reads the next one.
        with tempfile.TemporaryDirectory() as folder:
            helper = Path(folder) / "terms"
            helper.write_text("#!/bin/sh\nexec /usr/bin/awk '{ print $0; fflush() }'\n")
            helper.chmod(0o700)
            turns = [dict(text=f"Sample {n} " + "x" * 1100) for n in range(800)]
            annotate([dict(owner_turns=turns)], helper)
            self.assertEqual([t.get("terms") for t in turns], [t["text"] for t in turns])

    def test_tokenizer(self):
        helper = ROOT / ".build/PersonOS.app/Contents/Helpers/PersonOSVision"
        turn = dict(id="a", text="我希望学习摄影，记录家乡的变化。", at="2025-01-05T12:00:00Z")
        annotate([dict(owner_turns=[turn])], None)
        self.assertNotIn("terms", turn)
        if helper.is_file() and b"--terms" in helper.read_bytes():
            annotate([dict(owner_turns=[turn])], helper)
            self.assertTrue(turn["terms"])
            self.assertTrue(all(word in turn["text"] for word in turn["terms"]))


if __name__ == "__main__":
    unittest.main()
