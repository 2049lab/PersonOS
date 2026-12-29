"""Synthetic calendar series only."""

from __future__ import annotations

from datetime import date, timedelta
import json
from unittest import TestCase

if __package__:
    from .rhythm import mine
else:
    from rhythm import mine


def series(values, step=1):
    monday = date(2024, 2, 26)
    return {(monday + timedelta(days=i * step)).isoformat(): n for i, n in enumerate(values)}


class RhythmTests(TestCase):
    def test_sparse_calendar_and_weekday_support(self):
        out = mine(series([2, 4, 8], 7))
        self.assertEqual((out["n"], out["total"]), (3, 14))
        self.assertEqual(out["weekdays"][0], dict(days=3, total=14, q1=3, median=4, q3=6))
        self.assertIsNone(out["weekdays"][1]["median"])
        self.assertEqual([x["pairs"] for x in out["lags"]], [0, 2, 1, 0])
        self.assertTrue(all(row["r"] is None for row in out["lags"]))
        self.assertIsNone(out["extreme_count"])
        self.assertIsNone(mine(series([9, 11], 7))["weekdays"][0]["median"])

    def test_mad_order_and_reversal_invariance(self):
        data = series([1, 8, 9, 9, 10, 10, 11, 11, 12, 100])
        out = mine(data)
        self.assertEqual(out, mine(dict(reversed(list(data.items())))))
        self.assertEqual((out["method"], out["median"], out["mad"]), ("mad", 10, 1))
        self.assertAlmostEqual(out["low"], 10 - 3.5 * 1.4826)
        self.assertEqual(out["extremes"], [dict(day="2024-03-06", n=100), dict(day="2024-02-26", n=1)])

    def test_iqr_strict_fence_and_zero_spread(self):
        out = mine(series([2] * 5 + [4, 4, 7, 8]))
        self.assertEqual((out["method"], out["high"], out["extreme_count"]), ("iqr", 7, 1))
        self.assertEqual(out["extremes"][0]["n"], 8)
        self.assertEqual(mine(series([1, 2] * 4))["extreme_count"], 0)
        flat = mine(series([3] * 40))
        self.assertIsNone(flat["method"])
        self.assertIsNone(flat["extreme_count"])
        self.assertTrue(all(row["r"] is None for row in flat["lags"]))

    def test_extreme_list_is_bounded_but_count_is_complete(self):
        out = mine(series([1, 2, 3] * 20 + [60] * 14))
        self.assertEqual((out["extreme_count"], len(out["extremes"])), (14, 12))
        dates = [r["day"] for r in out["extremes"]]
        self.assertEqual(dates, sorted(dates))

    def test_exact_log_lag_and_pair_threshold(self):
        out = mine(series([2**i - 1 for i in range(1, 12)], 7))
        one, seven, fourteen, _ = out["lags"]
        self.assertEqual((one["pairs"], seven["pairs"], fourteen["pairs"]), (0, 10, 9))
        self.assertAlmostEqual(seven["r"], 1)
        self.assertIsNone(fourteen["r"])
        alternating = mine(series([1, 10] * 8))
        self.assertAlmostEqual(alternating["lags"][0]["r"], -1)

    def test_empty_and_invalid_input(self):
        out = mine({})
        self.assertEqual(len(out["weekdays"]), 7)
        self.assertIsNone(out["median"])
        json.dumps(out, allow_nan=False)
        for bad in ({"2024-01-01": True}, {"2024-01-01": 0}, {"2024-01-01": -1},
                    {"2024-01-01": 1.5}, {"2025-02-29": 1}, {"20240101": 1}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                mine(bad)
