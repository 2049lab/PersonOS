"""Use fictional L2 readings and the real, local TiMem implementation."""

from __future__ import annotations

import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from kristal import Kristal
from kristal.domain.memory.external import ExternalMemoryModel
from timem import Memory
from timem.passages import PassageIndex

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Scripts/session_memory"), str(ROOT / "Mac/Kristal")]
import retrieval
import search_index
import search_sources


def reading(sid, quote):
    return dict(
        id=sid,
        key="key-" + sid,
        item="item-" + sid,
        item_version=3,
        title="蓝色方案",
        summary="周五确认配色。",
        summary_refs=["U1"],
        claims=[dict(about="进度", text="延期一天", refs=["A2"])],
        signals=[dict(question="何时回访？", why="需要确认", refs=["U1"])],
        citations={
            "U1": dict(id="m1", at="2025-02-01T12:00:00+00:00"),
            "A2": dict(id="m2", at="2025-02-01T12:01:00+00:00"),
        },
        evidence={"U1": "备选方案", "A2": quote},
    )


class SessionRetrieval(unittest.TestCase):
    def test_standalone_calls_never_open_an_installed_archive(self):
        with patch.object(search_sources, "snapshot", side_effect=AssertionError("Unexpected archive access")):
            self.assertTrue(retrieval.search([reading("a", "片段")], "蓝色"))

    def test_identifier_is_exact_even_after_many_partial_hits(self):
        target = reading("a", "原始记录里的代号是F47K。")
        rows = [target] + [
            reading(f"z{i}", "XF47K 或 F47K2") for i in range(1001)
        ]
        (hit,) = retrieval.search(rows, "f47k")
        self.assertEqual(
            hit,
            dict(
                target,
                match=dict(
                    kind="引文",
                    path="$.evidence.A2",
                    text=target["evidence"]["A2"],
                    refs=["A2"],
                ),
            ),
        )

    def test_identifier_excludes_related_codes_and_source_ids(self):
        rows = [
            reading("F47K", "与代码无关"),
            reading("other", "F47K-04、Q.F47K、Q_F47K"),
        ]
        with retrieval.ReadingIndex(rows) as index:
            self.assertEqual(index.search("F47K"), [])
            self.assertEqual(index.search("F47K-05"), [])
            (hit,) = index.search("F47K-04")
            self.assertEqual(hit["id"], "other")

    def test_reuse_index_and_match_references(self):
        row = reading("one", "原始记录" * 300 + "Cedarleaf")
        with retrieval.ReadingIndex(iter([row])) as index:
            with patch.object(Memory, "ingest", side_effect=AssertionError):
                for term, path in (
                    ("蓝色", "$.summary"),
                    ("延期", "$.claims[0]"),
                    ("回访", "$.signals[0]"),
                    ("Cedarleaf", "$.evidence.A2"),
                ):
                    with self.subTest(term=term):
                        (hit,) = index.search(term)
                        self.assertEqual(hit["match"]["path"], path)
                        self.assertEqual(hit["citations"], row["citations"])
                        self.assertEqual(index.row(hit["item"]), row)
                self.assertIsNone(index.row("different"))
        index.close()
        self.assertIsNone(index.row(row["item"]))
        with self.assertRaises(RuntimeError):
            index.search("蓝色")

    def test_question_uses_kristal_external_recall_without_ingesting_a_journal(self):
        row = reading("one", "补充材料")
        with (
            patch.object(Kristal, "context", autospec=True, side_effect=Kristal.context) as context,
            patch.object(ExternalMemoryModel, "recall", autospec=True, side_effect=ExternalMemoryModel.recall) as external,
            patch.object(PassageIndex, "recall", autospec=True, side_effect=PassageIndex.recall) as passages,
            patch.object(Memory, "ingest", side_effect=AssertionError),
        ):
            with retrieval.ReadingIndex([row]) as index:
                term = "蓝色方案 是什么时候确认配色的"
                (hit,) = index.search(term)
                self.assertEqual(hit["item"], row["item"])
                self.assertEqual(hit["match"]["path"], "$.summary")
                context.assert_called_once()
                external.assert_called_once()
                passages.assert_called_once()
                self.assertEqual(set(passages.call_args.kwargs["allowed"]), {row["item"]})
                self.assertIsNone(passages.call_args.kwargs.get("vectors"))
                self.assertNotIn(term, str(context.call_args))

    def test_empty_and_ambiguous_input(self):
        self.assertEqual(retrieval.search([], "蓝色"), [])
        row = reading("one", "补充材料")
        with self.assertRaisesRegex(ValueError, "Ambiguous"):
            retrieval.ReadingIndex([row, row])

    def test_projection_failure_does_not_publish_a_partial_refresh(self):
        row = reading("one", "补充材料")
        with retrieval.ReadingIndex([row]) as index:
            with self.assertRaises(ValueError):
                index.sync({row["item"]: dict(row, citations={})}, {row["item"]: "changed"})
            self.assertEqual(index.row(row["item"]), row)
            self.assertEqual(index.search("蓝色"), [])
            index.sync({row["item"]: row}, {row["item"]: row["id"]})
            self.assertEqual([hit["item"] for hit in index.search("蓝色")], [row["item"]])

    def test_one_result_per_session_and_limit(self):
        rows = [reading(str(i), "蓝色 备选 蓝色") for i in range(15)]
        with retrieval.ReadingIndex(rows) as index:
            hits = index.search("蓝色")
        self.assertEqual(len(hits), 10)
        self.assertEqual(len({hit["key"] for hit in hits}), 10)

    def test_multi_part_match_preserves_primary_text_and_bounded_unique_references(self):
        row = reading("one", "青山 F47K")
        row["evidence"].update({f"A{i}": f"终点 F47K {i}" for i in range(3, 16)})
        row["citations"].update({f"A{i}": dict(row["citations"]["A2"], id=f"m{i}") for i in range(3, 16)})
        (hit,) = retrieval.search([row], "F47K")
        match = hit["match"]
        self.assertEqual(match["text"], row["evidence"]["A15"])
        self.assertEqual(match["refs"][0], "A15")
        self.assertGreater(len(match["refs"]), 1)
        self.assertEqual(len(set(match["refs"])), len(match["refs"]))
        self.assertLessEqual(len(match["refs"]), 8)


class InstalledSessionRetrieval(unittest.TestCase):
    def setUp(self):
        from test_original_search import Embeddings, snapshot

        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.support = Path(tmp.name)
        self.archive = self.support / "archive"
        self.encoder = Embeddings()
        self.row = reading("a", "雨" * 500 + "码头")
        view = snapshot("combined", self.row)
        view.items["other"] = "raw-only"
        view.raw_items = {"item-a": "raw-a", "other": "raw-only"}
        view.metadata["other"] = dict(version=1)
        view.documents = lambda ids, **kwargs: (
            dict(item=k, version=view.metadata[k]["version"], title="", note="", chunks=[dict(text="西门")])
            for k in ids)
        self.view = view
        self.enterContext(patch.object(search_index, "LocalEmbeddings", return_value=self.encoder))
        self.enterContext(patch.object(search_sources, "snapshot", return_value=view))
        self.stamp = self.enterContext(patch.object(search_sources, "stamp", return_value=view.stamp))
        self.store = self.support / "KristalRetrieval"

    def build(self):
        with closing(search_index.SharedIndex(self.support, self.encoder)) as shared:
            self.assertTrue(shared.acquire())
            shared.sync(self.view)
            self.assertEqual(len(shared.memory.items), 3)
        self.encoder.documents.clear()

    def search(self, term):
        return retrieval.search_installed([self.row], term, support=self.support, archive=self.archive)

    def test_only_l2_vectors_and_no_subset_refresh(self):
        self.build()
        # A copied index can omit the disposable process lock.
        (self.store / "owner.lock").unlink()
        paths = [self.store / "inputs.json", self.store / "index/manifest.json"]
        previous = [p.read_bytes() for p in paths]
        with (patch.object(search_index.SharedIndex, "sync_vectors", side_effect=AssertionError),
              patch.object(search_index.SharedIndex, "prune", side_effect=AssertionError),
              patch.object(self.view, "documents", side_effect=AssertionError)):
            (hit,) = self.search("乘船")
            self.assertEqual(hit["item"], "item-a")
            self.assertEqual(hit["match"]["path"], "$.evidence.A2")
            self.assertEqual(hit["match"]["refs"], ["A2"])
            self.assertIn("码头", hit["match"]["text"])
            self.assertFalse(self.search("日落方向"))
            self.assertFalse(self.search("西门"))
        self.assertFalse(self.encoder.documents)
        self.assertEqual([p.read_bytes() for p in paths], previous)

    def test_absent_busy_and_incompatible_index_fall_back_to_text(self):
        self.assertTrue(self.search("蓝色"))
        self.assertFalse(self.store.exists())
        self.build()
        with closing(search_index.SharedIndex(self.support, self.encoder)) as owner:
            self.assertTrue(owner.acquire())
            self.assertTrue(self.search("蓝色"))
            self.assertFalse(self.search("乘船"))
            self.assertFalse((self.store / "interactive.lock").exists())
        self.encoder.installed = False
        self.assertTrue(self.search("蓝色"))
        self.assertFalse(self.search("乘船"))
        self.encoder.installed = True
        with patch.object(self.encoder, "model_id", "other"):
            self.assertTrue(self.search("蓝色"))
            self.assertFalse(self.search("乘船"))
        self.assertTrue(self.search("乘船"))
        self.assertFalse(self.encoder.documents)

    def test_mismatched_and_changed_readings_withdraw_results(self):
        self.build()
        with patch.dict(self.view.readings, {"item-a": dict(self.row, summary="不同摘要")}):
            with self.assertRaises(retrieval.Changed):
                self.search("乘船")
        self.assertFalse(self.encoder.queries)
        self.stamp.return_value = "changed"
        with self.assertRaises(retrieval.Changed):
            self.search("蓝色")


if __name__ == "__main__":
    unittest.main()
