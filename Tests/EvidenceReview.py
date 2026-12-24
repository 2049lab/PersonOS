"""Exercise the read-only experiment with fictional data."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from evidence_review import (
    Search,
    follow,
    overlap_count,
    combine,
    check_scope,
    first_rank,
    verify_quote,
)


class EvidenceReviewTest(unittest.TestCase):
    def test_word_only_in_source(self):
        search = Search(
            ["轮渡改到哪个码头了", "火车票"],
            [
                ("s1", "轮渡时刻调整", "新码头是蓝桥码头", 1),
                ("s2", "校车时刻调整", "校车延迟", 2),
            ],
        )
        self.assertEqual(search.rank("轮渡改到哪个码头了"), ["s1"])
        self.assertEqual(search.rank("火车票"), [])

    def test_duplicate_evidence_does_not_take_two_places(self):
        search = Search(
            ["码头"], [("s1", "码头", "码头", 1), ("s2", "码头", "码头", 2)]
        )
        self.assertEqual(search.rank("码头"), ["s2", "s1"])
        self.assertEqual(first_rank(["s2", "s1"], {"s1"}), 2)
        self.assertIsNone(first_rank(["s2"], {"s1"}))

    def test_stale_missing_and_withdrawn(self):
        check_scope("a", "a", 2, 2)
        for args in (("a", "b", 2, 2), ("a", "a", 1, 2), (None, None, 2, 2)):
            with self.assertRaises(PermissionError):
                check_scope(*args)

    def test_combine(self):
        leaves = ["a", "b", "c", "d", "e", "f"]
        summary = {sid: {"轮渡"} for sid in leaves}
        question = "轮渡码头"
        search = Search(
            [question],
            [(sid, "轮渡", "码头" if sid == "f" else "", 1) for sid in leaves],
        )
        self.assertEqual(
            combine(question, leaves, ["f"], search, summary),
            ["a", "b", "c", "d", "f", "e"],
        )
        summary["b"].add("码头")
        self.assertEqual(combine(question, leaves, ["f"], search, summary), leaves)
        self.assertEqual(combine(question, [], [], search, summary), [])
        self.assertEqual(combine(question, ["f"], ["f"], search, summary), ["f"])

    def test_future(self):
        goal = ("安静轮渡", 100, {"old"})
        rows = [
            (sid, "安静轮渡", "", start)
            for sid, start in [
                ("past", 50),
                ("old", 101),
                ("future", 120),
                ("late", 2000000000),
            ]
        ]
        rows += [(str(i), "学校", "", i) for i in range(405)]
        search = Search([goal[0]], rows)
        self.assertEqual(follow(goal, search), ["future"])

    def test_accidental_term_overlap(self):
        goal = ("安静轮渡", 100, set())
        rows = [("other", "安静的公园附近有轮渡", "", 110)]
        rows += [(str(i), "学校", "", i) for i in range(105)]
        self.assertEqual(follow(goal, Search([goal[0]], rows)), [])

    def test_overlapping_recordings(self):
        text = "[12:00:00] user | " + "这是北码头的轮渡" * 5
        rows = [
            (0, 50000, "a", text),
            (1000, 50000, "b", text),
            (9000, 50000, "c", text),
        ]
        self.assertEqual(overlap_count(rows), 1)
        self.assertEqual(overlap_count(rows[:1] * 2), 0)
        self.assertEqual(
            overlap_count(rows[:1] + [(0, 50000, "c", "下周坐火车" * 8)]), 0
        )

    def test_quote(self):
        self.assertTrue(verify_quote("🚢到码头", [2, 4], "码头"))
        for span in ([3, 5], [-2, 4], [1, 2], None):
            self.assertFalse(verify_quote("🚢到码头", span, "码头"))


if __name__ == "__main__":
    unittest.main()
