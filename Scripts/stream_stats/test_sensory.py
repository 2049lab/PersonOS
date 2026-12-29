"""Synthetic transcript intervals and daily counts. No local sources are opened."""

from __future__ import annotations

import json
from unittest import TestCase

if __package__:
    from .sensory import speech, visual
else:
    from sensory import speech, visual


class SensoryTests(TestCase):
    def test_global_blockers_and_recording_denominator(self):
        inputs = [
            ("record", 0, 1000, "", False),
            ("record", 1000, 4000, "甲", True),
            ("record", 4000, 6000, "乙", True),
            ("other", 6000, 12_000, "", False),
            ("record", 7000, 8000, "丙", True),
            ("record", 10_000, 11_000, "丁", True),
            ("record", 12_000, 14_000, "戊", True),
            ("record", 15_000, 16_000, "己", True),
            ("record", 19_100, 20_000, "庚", True),
            ("absent", 22_000, 23_000, "", False),
        ]
        out = speech(iter(reversed(inputs)))
        self.assertEqual((out["visible"], out["confirmed"], out["overlap"], out["turns"]), (10, 7, 2, 5))
        self.assertEqual((out["recordings"], out["seconds"], out["span_seconds"]), (1, 8.9, 20))
        self.assertAlmostEqual(out["density"], 8.9 / 20)
        self.assertEqual((out["gaps"], out["within_1s"], out["over_3s"]), (3, 2, 1))
        self.assertEqual(out["gap"]["p50"], 1)
        self.assertIsNone(out["rate"])

    def test_interleaving_and_overlapping_owners(self):
        inputs = [
            ("r", 0, 1000, "甲", True), ("s", 1000, 2000, "乙", True),
            ("r", 2000, 3000, "丙", True), ("r", 4000, 6000, "丁", True),
            ("s", 5000, 7000, "戊", True),
        ]
        out = speech(inputs)
        self.assertEqual((out["overlap"], out["turns"], out["gaps"]), (2, 3, 0))
        self.assertEqual(out["span_seconds"], 12)
        self.assertIsNone(out["gap"]["p50"])

    def test_rate_uses_weighted_duration_and_leave_one_out(self):
        inputs = []
        for name, ms, text in (("private-a", 2000, "一 二。"), ("private-b", 4000, "嗯，〇"),
                               ("private-c", 20_000, "合成测试")):
            for _ in range(5):
                at = len(inputs) * 22_000
                inputs.append((name, at, at + ms, text, True))
        out = speech(inputs)
        self.assertEqual((out["rate_turns"], out["rate_recordings"], out["han"]), (15, 3, 40))
        self.assertEqual(out["rate_seconds"], 130)
        self.assertAlmostEqual(out["rate"], 40 * 60 / 130)
        self.assertEqual(out["rates"]["p50"], 30)
        self.assertEqual(out["by_recording"][0],
                         dict(key="R001", turns=5, seconds=100, rate=12, without=40))
        self.assertIsNone(speech(inputs[:10])["by_recording"][0]["without"])
        self.assertNotIn("private-", json.dumps(out))
        self.assertNotIn("合成测试", json.dumps(out, ensure_ascii=False))

    def test_rate_excludes_short_long_mixed_and_empty_without_splitting(self):
        data = [(1999, "甲"), (20_001, "乙"), (2000, "汉字A"), (2000, "。"), (2000, "甲。乙！")]
        out = speech(("private", i * 25_000, i * 25_000 + n, text, True)
                     for i, (n, text) in enumerate(data))
        self.assertEqual((out["turns"], out["rate_turns"], out["han"]), (5, 1, 2))
        self.assertIsNone(out["rates"]["p50"])
        with self.assertRaises(ValueError):
            speech([("private", 1000, 1000, "", False)])

    def test_visual_uses_capture_days_and_calendar_gaps(self):
        daily = {"2024-03-04": 1, "2024-02-28": 4, "2024-02-29": 2, "2024-03-01": 3}
        out = visual(dict(daily=daily, dated_n=10, dated_days=4, n=50))
        self.assertEqual((out["n"], out["days"], out["span_days"]), (10, 4, 6))
        self.assertEqual((out["peak"], out["top_1"], out["top_10"]), (4, 0.4, 1))
        self.assertAlmostEqual(out["effective_days"], 100 / 30)
        self.assertEqual(out["months"], {"2024-02": 6, "2024-03": 4})
        self.assertEqual(out["day_counts"]["p50"], 2.5)
        self.assertEqual(out["gap"]["p75"], 2)
        self.assertEqual((out["gaps"], out["consecutive"], out["longest_run"]), (3, 2, 3))
        with self.assertRaises(ValueError):
            visual(dict(daily=daily, dated_n=50))

    def test_empty_and_single_observation(self):
        self.assertIsNone(speech([])["density"])
        self.assertIsNone(visual({"daily": {}})["coverage"])
        out = visual({"daily": {"2026-01-01": 2}})
        self.assertEqual((out["longest_run"], out["effective_days"], out["day_counts"]["p90"]), (1, 1, 2))
        self.assertIsNone(out["gap"]["p10"])
        self.assertEqual(visual({"daily": {f"2026-01-{i:02d}": 1 for i in range(1, 21)}})["top_10"], .5)
