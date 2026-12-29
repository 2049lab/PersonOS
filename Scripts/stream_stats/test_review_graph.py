"""Synthetic checks for rebuilding a graph from an aggregate snapshot alone."""
from __future__ import annotations

from collections import Counter
from copy import deepcopy
from unittest import TestCase

if __package__:
    from . import explore, measure, review_graph
else:
    import explore, measure, review_graph


def snapshot(lines):
    rows = [(f"2025-02-{i+1:02d}", f"U{i % 3}", text) for i, text in enumerate(lines)]
    words = {}
    for word in sorted(set(" ".join(lines).split()) - {"-"}):
        hits = [(d, room) for d, room, t in rows if word in t.split()]
        rooms = Counter(room for _, room in hits)
        days = Counter(d for d, _ in hits)
        words[word] = dict(word=word, kind="英文整词", n=len(hits), rooms=len(rooms),
                           days=len(days), byRoom=rooms, byDay=days, common=True, rank=None)
    pairs, skipped = measure.cooccurrence(rows, words)
    return dict(words=words, pairs=pairs, rows=len(rows), skipped=skipped,
                clusters=[{"original": True}], comparisons=[])


class ReviewGraphTests(TestCase):
    def test_review_is_independent_of_previous_flags_and_preserves_statistics(self):
        sample = snapshot(["ash elm pine cedar"] * 3 + ["elm", "ash", "birch"] + ["-"] * 8)
        words = sample["words"]
        words["pine"]["review"] = {"label": "忽略"}
        words["cedar"]["kind"] = "固定字串"
        words["elm"]["review"] = {"label": "保留"}
        words["ash"]["kind"] = "观察词"
        before = deepcopy(sample)
        review_graph.attach(sample)
        review_graph.attach(sample)
        graph = sample.pop("kept_graph")
        self.assertEqual(sample, before)
        self.assertEqual(graph["ranks"], {"ash": .5, "elm": .5})
        self.assertEqual(graph["clusters"], [dict(terms=["ash", "elm"], size=2, rooms=3, days=5, n=5)])
        words["elm"]["review"] = {"label": "忽略"}
        review_graph.attach(sample)
        self.assertEqual(sample["kept_graph"], dict(ranks={}, clusters=[], comparisons=[]))

    def test_full_membership_union_and_stable_order(self):
        terms = ["a" + chr(97+i) for i in range(11)]
        sample = snapshot([" ".join(terms)] * 3 + [terms[-1]] + ["-"] * 10)
        sample["words"][terms[-1]]["byRoom"] = {"U0": 1, "U1": 1, "U2": 1, "U3": 1}
        sample["words"][terms[-1]]["rooms"] = 4
        review_graph.attach(sample)
        first = sample["kept_graph"]
        self.assertEqual(first["clusters"], [dict(terms=terms, size=11, rooms=4, days=4)])
        sample["pairs"].reverse()
        review_graph.attach(sample)
        self.assertEqual(first, sample["kept_graph"])

    def test_eligible_rows_for_lift_and_no_union_inference_with_dense_rows(self):
        dense = " ".join("z" + chr(97 + i//26) + chr(97 + i%26) for i in range(61))
        sample = snapshot(["ash elm"] * 3 + ["-"] * 2 + [dense + " ash"])
        self.assertEqual(sample["skipped"], 1)
        review_graph.attach(sample)
        self.assertFalse(sample["kept_graph"]["clusters"])
        sample["rows"] += 1
        review_graph.attach(sample)
        self.assertEqual(sample["kept_graph"]["clusters"], [dict(terms=["ash", "elm"], size=2,
                                                                  days=4, rooms=3)])

    def test_nontrivial_rank_and_filtered_ties(self):
        sample = snapshot(["ash elm pine"] * 3 + ["ash elm birch"] * 3 + ["oak"] * 6 + ["-"] * 12)
        words = sample["words"]
        words["oak"].update(byRoom={"U4": 6}, rooms=1)
        words["elm"]["review"] = {"label": "忽略"}
        expected = explore.graph_rank({w: dict(common=w == "elm") for w in words}, sample["pairs"])
        review_graph.attach(sample)
        result = sample["kept_graph"]
        self.assertEqual(result["ranks"], expected)
        self.assertGreater(result["ranks"]["ash"], result["ranks"]["pine"])
        self.assertAlmostEqual(sum(result["ranks"].values()), 1)
        self.assertEqual(result["comparisons"], [dict(a="ash", b="oak", n=6, gap=2)])

    def test_empty_and_incomplete_samples(self):
        for sample in ({}, {"words": {"ash": {"kind": "英文整词"}}}):
            review_graph.attach(sample)
            self.assertEqual(sample["kept_graph"], dict(ranks={}, clusters=[], comparisons=[]))
