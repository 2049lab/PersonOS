"""Synthetic single-stream checks. No local input adapters or model providers."""

from __future__ import annotations

import copy
from collections import Counter
from unittest import TestCase

if __package__:
    from .clusters import cluster
else:
    from clusters import cluster


def hits(text, words):
    return Counter(w for w in text.split() if w in words)


def corpus(lines, fixed=()):
    rows = [(f"2025-01-{i % 5 + 1:02d}", f"U{i % 3}", line) for i, line in enumerate(lines)]
    counts = Counter(w for line in lines for w in set(line.split()))
    words = {w: {"n": n, "kind": "固定字串" if w in fixed else "观察词"}
             for w, n in counts.items() if w != "-"}
    return rows, words


def groups(lines):
    return cluster(*corpus(lines), hits)


class ClusterTests(TestCase):
    def test_empty_and_sparse(self):
        self.assertEqual(cluster([], {}, hits), [])
        self.assertEqual(groups(["aa"] * 10), [])
        self.assertEqual(groups(["aa bb aa bb"] * 2 + ["-"] * 8), [])

    def test_binary_support_excludes_fixed_and_counts_union(self):
        rows, words = corpus(["aa aa bb cc"] * 3 + ["aa"] + ["bb"] + ["-"] * 7, {"cc"})
        self.assertEqual(cluster(rows, words, hits), [
            dict(terms=["aa", "bb"], size=2, n=5, days=5, rooms=3)
        ])

    def test_thresholds_include_exact_boundary(self):
        self.assertEqual(len(groups(["aa bb"] * 3 + ["-"] * 3)), 1)
        self.assertEqual(groups(["aa bb"] * 3 + ["-"] * 2), [])
        lines = ["aa bb"] * 3 + ["aa"] * 27 + ["-"] * 50
        self.assertEqual(len(groups(lines)), 1)
        self.assertEqual(groups(lines + ["aa"]), [])

    def test_no_containment_or_partial_han_overlap_even_via_bridge(self):
        for left, right in (("蓝天", "蓝天空"), ("火车", "车站"), ("西瓜汁", "瓜汁杯"),
                            ("瓜汁杯", "西瓜汁"), ("road", "broad")):
            with self.subTest(left=left, right=right):
                self.assertEqual(groups([f"{left} {right}"] * 3 + ["-"] * 7), [])
                merged = groups([f"{left} {right} lamp"] * 3 + ["-"] * 7)
                self.assertEqual([g["size"] for g in merged], [2])

    def test_one_bridge_cannot_collapse_two_dense_sets(self):
        lines = ["aa bb cc"] * 6 + ["dd ee ff"] * 6 + ["cc dd"] * 3 + ["-"] * 60
        self.assertEqual([set(g["terms"]) for g in groups(lines)],
                         [{"aa", "bb", "cc"}, {"dd", "ee", "ff"}])

    def test_strength_breaks_lexical_order_and_ties_are_stable(self):
        lines = ["aa bb zz"] * 3 + ["zz aa"] * 2 + ["zz bb"] * 2 + ["-"] * 23
        rows, words = corpus(lines)
        original = copy.deepcopy((rows, words))
        result = cluster(rows, words, hits)
        self.assertEqual(result[0]["terms"], ["zz", "aa", "bb"])
        self.assertEqual(cluster(rows[::-1], dict(reversed(list(words.items()))), hits), result)
        self.assertEqual((rows, words), original)

    def test_display_limit_does_not_limit_coverage(self):
        terms = [chr(97+i)*2 for i in range(12)]
        group = groups([" ".join(terms)] * 3 + [terms[-1]] + ["-"] * 16)
        self.assertEqual(group, [dict(terms=terms[:10], size=12, n=4, rooms=3, days=4)])

    def test_long_event_cannot_create_edges_but_can_add_coverage(self):
        long = " ".join(["aa", "bb"] + [f"w{i}" for i in range(59)])
        self.assertEqual(groups([long] * 4 + ["-"] * 16), [])
        result = groups(["aa bb"] * 3 + [long] + ["-"] * 12)
        self.assertEqual(result[0]["n"], 4)
