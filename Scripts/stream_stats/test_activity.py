"""Synthetic checks for single-source activity summaries."""

from __future__ import annotations

from unittest import TestCase

if __package__:
    from .activity import summarize
else:
    from activity import summarize


def row(unit: str, day: str, count: int = 1) -> dict:
    return {"unit": unit, "day": day, "count": count}


class ActivityTests(TestCase):
    def test_empty(self):
        self.assertEqual(summarize([]), {
            "total": 0, "days": 0, "units": [], "top_count": None, "top_days": None,
        })

    def test_days_overlap_and_duplicate_rows_combine(self):
        items = [
            row("A", "2024-03-01", 2), row("B", "2024-03-01"),
            row("B", "2024-02-28"), row("A", "2024-03-01", 3),
            row("B", "2024-02-29"), row("B", "2024-03-03"),
            row("A", "2024-03-05"),
        ]
        original = [item.copy() for item in items]
        result = summarize(items)
        self.assertEqual(items, original)
        self.assertEqual(result, summarize(items[::-1]))
        self.assertEqual(result, {
            "total": 10, "days": 5,
            "units": [
                {"unit": "A", "count": 6, "days": 2, "peak": 5,
                 "first": "2024-03-01", "last": "2024-03-05", "streak": 1},
                {"unit": "B", "count": 4, "days": 4, "peak": 1,
                 "first": "2024-02-28", "last": "2024-03-03", "streak": 3},
            ],
            "top_count": {"unit": "A", "value": 6, "share": 0.6},
            "top_days": {"unit": "B", "value": 4, "share": 0.8},
        })

    def test_ties_and_year_boundary(self):
        result = summarize([
            row("A", "2025-01-01", 3),
            row("C", "2024-12-31"), row("C", "2025-01-01", 2),
            row("B", "2025-01-01"), row("B", "2024-12-31", 2),
            row("D", "2024-12-31"), row("D", "2025-01-01"),
        ])
        self.assertEqual([u["unit"] for u in result["units"]], ["B", "C", "A", "D"])
        self.assertEqual(result["top_count"]["unit"], "B")
        self.assertEqual(result["top_days"], {"unit": "B", "value": 2, "share": 1})
        self.assertEqual(result["units"][0]["streak"], 2)
        self.assertEqual(result["units"][2]["streak"], 1)

    def test_invalid_input(self):
        for bad in ({"unit": " "}, {"day": "2025-02-29"}, {"day": "20250101"},
                    {"count": 0}, {"count": -1}, {"count": True}, {"count": 1.5}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                summarize([{**row("A", "2025-01-01"), **bad}])
