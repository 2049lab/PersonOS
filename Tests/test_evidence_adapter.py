"""Exercise the bundled Kristal adapter with synthetic, scoped TiMem evidence."""
from __future__ import annotations

import sys
import unittest
from datetime import datetime, timezone
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory
from unittest.mock import patch

KRISTAL = Path(__file__).resolve().parents[1] / "Mac/Kristal"
sys.path.insert(0, str(KRISTAL))

from evidence_adapter import PassageMemory, PassageSource
from evidence_adapter.vector_cache import Page, numpy_backend
from kristal import Kristal
from timem.evidence import EvidencePolicy
from timem.passages import Hit, PassageIndex, Turn

NOW = datetime(2025, 1, 1, tzinfo=timezone.utc)


class EvidenceAdapterTests(unittest.TestCase):
    def test_order_scope_span_and_alias_provenance(self):
        scope = {"a": "reading-a", "b": "reading-b", "c": "reading-c", "d": "reading-d"}
        allowed = {"a": "reading-a", "b": "reading-b", "c": "stale", "d": "reading-d"}
        trace = {}
        policy = object()

        def originals(keys):
            for key in keys:
                yield dict(item=key, version=1, chunks=["🌲cedar cabinets"], title="cedar",
                           channel="notes", context_types=frozenset({"knowledge"}), at=NOW)

        def recall(query, **options):
            self.assertEqual(query, "cedar")
            self.assertIs(options["policy"], policy)
            self.assertEqual(options["limit"], 2)
            aliases = {key: alias for alias, key in options["groups"].items()}
            self.assertEqual(set(options["allowed"]), {aliases[k] for k in ("a", "b", "d")})
            options["trace"]["pool"] = {aliases["a"]: dict(rank=1),
                                         aliases["b"]: dict(representative=aliases["a"])}
            return [Hit(aliases["a"], 0, parts=(0,), span=(1, 6), ranges=((0, 1, 8),),
                        copies=(aliases["b"], aliases["c"], "unknown", aliases["a"])),
                    Hit(aliases["d"], 0, parts=(0,))]

        with PassageMemory() as reader:
            reader.prepare(scope, dict.fromkeys(scope, 1), lambda key: PassageSource(NOW, ("cedar",)),
                           originals=dict.fromkeys(scope, "raw"), load_originals=originals)
            with patch.object(PassageIndex, "recall", side_effect=recall):
                hits = reader.context("cedar", allowed=allowed, readings=False, limit=2, policy=policy,
                                      trace=trace)
            self.assertEqual([hit.item for hit in hits], ["a", "d"])
            self.assertEqual(hits[0].copies, ("b",))
            self.assertEqual(hits[0].span, (1, 6))
            self.assertEqual(hits[0].ranges, ((0, 1, 8),))
            self.assertTrue(hits[0].raw and hits[0].segment)
            self.assertEqual(trace["pool"], {"a": dict(rank=1), "b": dict(representative="a")})

    def test_copy_requires_its_own_ledger_link(self):
        scope = dict.fromkeys((str(i) for i in range(180)), "revision")
        # Use two handles on separate ledger segments.
        allowed = {"0": "revision", "179": "revision"}

        def quotation(key):
            return PassageSource(NOW, ("A balsam tree",), quotes=frozenset({0}))

        with PassageMemory() as reader:
            reader.prepare(scope, dict.fromkeys(scope, 4), quotation)
            first, second = reader.context("balsam", allowed=allowed)
            self.assertNotEqual(first.segment, second.segment)
            policy = EvidencePolicy()
            result, = reader.context("balsam", allowed=allowed, policy=policy)
            self.assertEqual(result.copies, (second.item,))
            original = Kristal.context

            def drop_copy_link(*args, **kwargs):
                package = original(*args, **kwargs)
                package["segments"] = [s for s in package["segments"] if s["segment_id"] == first.segment]
                return package

            with patch.object(Kristal, "context", drop_copy_link):
                hit, = reader.context("balsam", allowed=allowed, policy=policy)
                self.assertEqual((hit.item, hit.copies), (first.item, ()))

    def test_reading_and_original_never_swap_positions_or_spend_the_budget_twice(self):
        scope = {"work": "combined"}

        def originals(keys):
            yield dict(item="work", version=3, at=NOW, chunks=["🧭 cedar " + "a" * 300, "cedar"],
                       turns=(Turn("u", "user"), Turn("a", "assistant")), context_types={"session"})

        def reading(key):
            return PassageSource(NOW, ("Summary", "Cedar material"))

        with PassageMemory() as reader:
            reader.prepare(scope, {"work": 3}, reading, originals={"work": "raw"}, load_originals=originals)
            policy = EvidencePolicy(context_type="session", intent="continue", max_chars=256)
            trace = {}
            hit, = reader.context("cedar", allowed=scope, policy=policy, trace=trace)
            self.assertEqual((hit.item, hit.raw, hit.span), ("work", True, (2, 7)))
            self.assertEqual(hit.ranges, ((0, 0, 256),))
            self.assertEqual(set(trace["pool"]), {"work"})
            self.assertEqual(trace["pool"]["work"]["rank"], 1)

    def test_vector_must_describe_the_same_authorized_view_and_version(self):
        scope = {"work": "revision"}
        with PassageMemory() as reader:
            reader.prepare(scope, {"work": 3}, lambda key: PassageSource(NOW, ("fir",)))
            for key, version in (("work", 2), ("another", 3)):
                vector = dict(item=key, version=version, chunk=0, score=0.9)
                with patch.object(PassageIndex, "recall", return_value=[Hit("work", None, vector)]):
                    self.assertEqual(reader.context("cedar", allowed=scope), [])

    def test_replacement_withdrawal_and_missing_segment(self):
        with PassageMemory() as reader:
            scope = {"x": "first"}
            reader.prepare(scope, {"x": 1}, lambda key: PassageSource(NOW, ("fern",)))
            self.assertEqual(reader.context("fern", allowed=scope)[0].version, 1)
            original = Kristal.context

            def without_segments(*args, **kwargs):
                package = original(*args, **kwargs)
                package["segments"] = []
                return package

            with patch.object(Kristal, "context", without_segments):
                trace = {}
                self.assertEqual(reader.context("fern", allowed=scope, trace=trace, policy=EvidencePolicy()), [])
                self.assertEqual(trace, {})
            new = {"x": "second"}
            reader.prepare(new, {"x": 2}, lambda key: PassageSource(NOW, ("ash",)))
            self.assertEqual(reader.context("ash", allowed=scope), [])
            self.assertEqual(reader.context("fern", allowed=new), [])
            self.assertEqual(reader.context("ash", allowed=new)[0].version, 2)
            reader.prepare({}, {}, lambda key: None)
            self.assertEqual(reader.context("ash", allowed=new), [])

    def test_packaged_runtime_shortlists_vectors_with_numpy(self):
        backend = numpy_backend()
        self.assertIsNotNone(backend, "Install the bundled NumPy wheel for vector scoring")
        self.assertIn(f"numpy=={backend.__version__}", (KRISTAL / "requirements.txt").read_text().splitlines())
        page = Page.assemble([
            ((1, "first", 0), pack("<2f", 0, 1)),
            ((2, "second", 0), pack("<2f", 1, 0)),
        ])
        hits = list(page.ranked([1.0, 0.0], allowed=page.memories, limit=1))
        self.assertEqual(hits, [("second", 0, 1.0)])

    def test_shared_page_only_scores_permitted_vectors(self):
        page = Page.assemble([
            ((1, "hidden", 0), pack("<2f", 1, 0)),
            ((2, "visible", 0), pack("<2f", 0, 1)),
        ])
        hits = list(page.ranked([1.0, 0.0], allowed={"visible"}, limit=1))
        self.assertEqual(hits, [("visible", 0, 0.0)])
        with patch.dict(sys.modules, {"numpy": None}):
            self.assertIsNone(numpy_backend())
            self.assertEqual(list(page.ranked([1.0, 0.0], allowed={"visible"}, limit=1)), hits)

    def test_vectors_respect_allowed_subset_after_warm_and_prune(self):
        class Encoder:
            dim = 2

            def embed(self, texts, **kwargs):
                return [[1.0, 0.0] for _ in texts]

        scope = {"one": "r1", "two": "r2"}
        with TemporaryDirectory() as folder, PassageMemory() as reader:
            reader.connect(Path(folder), Encoder(), model_id="synthetic")
            reader.prepare(scope, dict.fromkeys(scope, 1), lambda key: PassageSource(NOW, (key,)))
            reader.sync_vectors(scope, lambda keys: [dict(item=k, chunks=[k], version=1) for k in keys],
                                reconcile=lambda: None)
            self.assertTrue(reader.warm())
            for key in scope:
                hit, = reader.context("alpine", allowed={key: scope[key]}, limit=1)
                self.assertEqual((hit.item, hit.vector["item"]), (key, key))
            reader.prune({"one": "r1"}, reconcile=lambda: None)
            self.assertEqual(reader.context("alpine", allowed={"two": "r2"}), [])
            self.assertEqual(reader.context("alpine", allowed=scope)[0].item, "one")


if __name__ == "__main__":
    unittest.main()
