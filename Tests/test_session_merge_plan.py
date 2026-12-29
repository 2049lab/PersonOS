"""Exercise long-session merge trees without a database or model service."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [
    str(ROOT / subdir)
    for subdir in ("Scripts/session_memory", "Scripts/stream_stats", "Mac/Kristal")
]

import merge_plan
import reading


class MergePlanTests(unittest.TestCase):
    def test_small_sessions_preserve_existing_merge_fingerprints(self):
        self.assertEqual(merge_plan.plan([]), [])
        self.assertEqual(merge_plan.plan(["a"]), [])
        for size in range(2, 5):
            tokens = list("abcd"[:size])
            self.assertEqual(
                merge_plan.plan(tokens),
                [(reading.digest(["merge", tokens]), -1, tokens)],
            )

    def test_order_positions_and_reuse_across_appends(self):
        tokens = [str(n) for n in range(65)]
        nodes = merge_plan.plan(tokens)
        self.assertEqual(nodes, merge_plan.plan(tokens))
        leaves = {token: [token] for token in tokens}
        for index, (parent, position, children) in enumerate(nodes):
            self.assertEqual(position, -1 if index == len(nodes) - 1 else -2 - index)
            self.assertIn(len(children), range(2, 5))
            self.assertEqual(parent, reading.digest(["merge", children]))
            leaves[parent] = [leaf for child in children for leaf in leaves.pop(child)]
        root, _, children = nodes[-1]
        self.assertEqual(leaves, {root: tokens})
        self.assertEqual(children, [merge_plan.plan(tokens[:-1])[-1][0], tokens[-1]])

    def test_every_leaf_can_be_cited_through_a_long_session(self):
        messages = [
            dict(
                id=f"turn-{n}",
                role="user" if n % 2 else "assistant",
                text=f"第{n}项方案",
                at="2026-02-02T08:00:00+08:00",
                offset=n,
            )
            for n in range(73)
        ]

        def reply(ref):
            return reading.encode(
                dict(
                    id="S",
                    title="方案讨论",
                    summary="方案" * 175,
                    summary_refs=[ref],
                    claims=[],
                    signals=[],
                )
            )

        def read_leaf(prompt):
            packet = json.loads(prompt[len(reading.PROMPT) :])
            return reply(packet["messages"][0][0])

        leaves = {reading.digest(t): reading.analyze(read_leaf, [t]) for t in messages}
        # Even the summaries alone cannot fit in one prompt.
        self.assertGreater(sum(len(r["summary"]) for r in leaves.values()), 24000)
        nodes = merge_plan.plan(list(leaves))

        def select_evidence(prompt):
            evidence = json.loads(prompt[len(reading.PROMPT) :])["evidence"]
            for ref, excerpt in evidence.items():
                if excerpt == target["text"]:
                    return reply(ref)
            return reply(next(iter(evidence)))

        for target in messages:
            answers = leaves.copy()
            for parent, _, children in nodes:
                answers[parent] = reading.analyze(
                    select_evidence, [answers[child] for child in children]
                )
            result = answers[nodes[-1][0]]
            (ref,) = result["summary_refs"]
            self.assertEqual(result["evidence"][ref], target["text"])
            citation = result["citations"][ref]
            for field in ("id", "role", "at", "offset"):
                self.assertEqual(citation[field], target[field])


if __name__ == "__main__":
    unittest.main()
