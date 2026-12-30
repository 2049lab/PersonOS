"""Exercise the public text path with synthetic, versioned evidence only."""

from __future__ import annotations

import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Mac/Kristal"), str(ROOT / "Scripts/session_memory")]

import retrieval


def reading():
    return dict(
        id="session", item="source", item_version=7, title="Cedar", summary="A trip",
        summary_refs=["A"], claims=[], signals=[],
        evidence={"A": "Lake", "B": "海边 Z17 日出", "C": "Z178"},
        citations={key: dict(id=key, at="2025-01-01T00:00:00Z") for key in "ABC"},
    )


class PublicRetrieval(unittest.TestCase):
    def test_revised_reading_cannot_reuse_a_prior_grant_or_part(self):
        with retrieval.ReadingIndex([reading()]) as reader:
            self.assertEqual(reader.search("Lake")[0]["match"]["refs"], ["A"])
            revised = dict(reading(), item_version=8, evidence={"C": "Lake", "A": "Forest"})
            reader.sync({"source": revised}, {"source": "next"})
            self.assertEqual(reader.memory.context("Lake", allowed={"source": "session"}, limit=1), [])
            [hit] = reader.memory.context("Lake", allowed={"source": "next"}, limit=1)
            self.assertEqual((hit.item, hit.version, hit.raw), ("source", 8, False))
            self.assertEqual(reader.match(hit)["match"]["refs"], ["C"])
            self.assertEqual(reader.search("Z17"), [])

    def test_authorized_parts_and_identifiers(self):
        with retrieval.ReadingIndex([reading()]) as reader:
            self.assertEqual(reader.search("Cedar Lake"), [])
            self.assertEqual(reader.search("Cedar", allowed=[]), [])
            self.assertEqual(reader.search(" "), [])
            self.assertEqual(reader.search("Z1"), [])
            self.assertEqual(reader.search("z17")[0]["match"]["refs"], ["B"])
            self.assertEqual(reader.search("日出 z17")[0]["match"]["refs"], ["B"])
            self.assertEqual(reader.memory.context("Lake", allowed={"source": "old"}, limit=1), [])
            reader.sync({}, {})
            self.assertEqual(reader.search("Lake"), [])

    def test_desktop_rechecks_access_and_preserves_raw_offsets(self):
        import original_search
        import search_sources

        view = Mock(stamp="one", local={}, by_kind={}, metadata={"source": dict(version=7)}, items={"source": "v7"},
                    raw_items={"source": "raw7"}, readings={"source": reading()})
        view.documents.return_value = [
            dict(item="source", version=7, title="", note="", chunks=[
                dict(text="  pine path", offset=8, role="user", message="m1", at="2025-01-01T00:00:00Z")
            ])
        ]
        encoder = Mock(installed=False)
        with (TemporaryDirectory() as tmp,
              patch.object(search_sources, "snapshot", return_value=view),
              patch.object(search_sources, "stamp", return_value=view.stamp) as stamp,
              closing(original_search.DesktopSearch(Path(tmp), encoder)) as worker):
            def query(term, version=7, excluded=(), readings=False, **context):
                return worker.call(dict(archive=tmp, term=term, allowed={"source": version}, excluded=excluded,
                                        readings=readings, limit=2, **context))["hits"]

            [hit] = query("pine")
            self.assertEqual((hit["version"], hit["raw"], hit["citations"][0]["offset"]), (7, True, 10))
            self.assertTrue(hit["segment"])
            self.assertEqual(query("pine", version=6), [])
            self.assertEqual(query("pine", excluded=["source"]), [])
            self.assertEqual(query("Z17"), [])
            self.assertEqual(query("Z17", readings=True)[0]["citations"][0]["id"], "B")
            verify = dict(context_type="original", intent="verify", readings=True)
            self.assertFalse(query("Z17", **verify))
            original, = query("pine", **verify)
            self.assertEqual(original["citations"][0]["id"], "m1")
            stamp.return_value = "withdrawn"
            self.assertEqual(query("pine"), [])
            self.assertEqual(list(Path(tmp).iterdir()), [])
            encoder.embed.assert_not_called()
            encoder.warm.assert_not_called()

    def test_unstable_projection_reopens_only_current_originals_without_publishing(self):
        import original_search
        import search_sources

        raw = Mock(stamp="raw", local={}, by_kind={}, readings={}, metadata={"source": dict(version=7)},
                   items={"source": "raw7"}, raw_items={"source": "raw7"})
        raw.documents.return_value = [
            dict(item="source", version=7, title="", note="", chunks=[
                dict(text="  pine path", offset=8, role="user", message="m1", at="2025-01-01T00:00:00Z")
            ])
        ]

        def snapshot(*args, readings=True, **kwargs):
            if readings:
                raise search_sources.InputsChanging("Updating projection")
            return raw

        with (TemporaryDirectory() as tmp,
              patch.object(search_sources, "snapshot", side_effect=snapshot),
              patch.object(search_sources, "stamp", return_value=raw.stamp) as stamp,
              closing(original_search.DesktopSearch(Path(tmp), Mock(installed=False))) as worker,
              patch.object(worker.shared, "prune") as prune,
              patch.object(worker.shared, "sync_vectors") as sync):
            request = dict(archive=tmp, term="pine", allowed={"source": 7}, excluded=[], readings=True,
                           context_type="session", intent="continue", limit=1, max_chars=400)
            hit, = worker.call(request)["hits"]
            self.assertEqual((hit["raw"], hit["version"], hit["citations"][0]["offset"]), (True, 7, 10))
            self.assertFalse(stamp.call_args.kwargs["readings"])
            self.assertIsNone(worker.view)
            self.assertFalse(worker.call(dict(request, allowed={"source": 6}))["hits"])
            self.assertFalse(worker.call(dict(request, excluded=["source"]))["hits"])
            self.assertFalse(worker.call(dict(request, term="Lake"))["hits"])
            stamp.return_value = "revoked"
            self.assertFalse(worker.call(request)["hits"])
            stamp.side_effect = search_sources.InputsChanging("Changed during verification")
            self.assertFalse(worker.call(request)["hits"])
            prune.assert_not_called()
            sync.assert_not_called()

    def test_multiple_readings_share_one_excerpt_budget(self):
        self.check_budget(raw=False)

    def test_raw_vector_and_text_hits_share_one_citation_budget(self):
        self.check_budget(raw=True)

    def check_budget(self, *, raw):
        import original_search
        import search_sources

        class Encoder:
            dim = 3
            model_id = "mock-reading"
            installed = True

            def embed(self, texts, *, query=False, instruct=""):
                return [[1., 0., 0.] if "湖边" in t or "lakeside" in t else [0., 1., 0.] for t in texts]

            def close(self):
                pass

        # The earlier reading spans multiple windows. Its successor's vector
        # window number must never be used as the reading's part number.
        rows = {str(i): dict(reading(), id=f"reading-{i}", item=str(i), title="Water",
                             evidence={"B": "x" * 520, "A": "🌿" * 100 + f"湖边{i}" + "🌊" * 67})
                for i in range(4)}
        scope = dict.fromkeys(rows, "v7")
        view = Mock(stamp="one", local={}, by_kind={}, metadata=dict.fromkeys(rows, dict(version=7)),
                    items=scope, raw_items=scope if raw else {}, readings={} if raw else rows)
        view.documents.return_value = [
            dict(item=key, version=7, title=row["title"], note="", chunks=[
                dict(text=row["evidence"]["A"], offset=0, role="user", message="m1", at="2025-01-01T00:00:00Z")
            ]) for key, row in rows.items()
        ] if raw else []
        with (TemporaryDirectory() as tmp,
              patch.object(search_sources, "snapshot", return_value=view),
              patch.object(search_sources, "stamp", return_value=view.stamp),
              closing(original_search.DesktopSearch(Path(tmp), Encoder())) as worker):
            worker.maintain(view, wait=True)
            for term, mode in [("湖边", "text"), ("lakeside", "auto")]:
                with self.subTest(term=term):
                    request = dict(archive=tmp, term=term, allowed=dict.fromkeys(rows, 7), excluded=[],
                                   readings=True, limit=4, retrieval=dict(mode=mode))
                    full = worker.call(request)["hits"]
                    self.assertEqual(len(full), len(rows))
                    short = worker.call(dict(request, max_chars=256))["hits"]
                    self.assertTrue(short)
                    self.assertLessEqual(sum(len(hit["excerpt"]) for hit in short), 256)
                    if raw:
                        self.assertLessEqual(sum(c["length"] for hit in short for c in hit["citations"]), 256)
                    for hit in short:
                        self.assertTrue(hit["excerpt"])
                        if mode == "text":
                            self.assertIn(term, hit["excerpt"])
                        self.assertIn(hit["excerpt"], rows[hit["item"]]["evidence"]["A"])
                        self.assertEqual(hit["citations"][0]["id"], "m1" if raw else "A")
                    if not raw:
                        self.assertFalse(worker.call(dict(request, context_type="original"))["hits"])

    def test_scheduled_refresh_defers_churn_and_resumes_on_next_tick(self):
        import original_search
        import search_sources

        with (patch.object(original_search, "DesktopSearch") as factory,
              patch.object(search_sources, "stamp", return_value="new")):
            worker = factory.return_value
            worker.shared.requested.return_value = False
            worker.shared.memory.needs_sync.return_value = False
            worker.snapshot.return_value = Mock(stamp="old", readings={})
            self.assertIs(original_search.sync("support", "archive"), False)
            self.assertEqual(worker.snapshot.call_count, 3)
            worker.close.assert_called_once()
            worker.snapshot.return_value.stamp = "new"
            self.assertIs(original_search.sync("support", "archive"), True)
            self.assertEqual(worker.snapshot.call_count, 4)

    def test_scheduled_refresh_distinguishes_revision_races_from_invalid_data(self):
        import original_search
        import search_sources

        with patch.object(original_search, "DesktopSearch") as factory:
            worker = factory.return_value
            worker.shared.requested.return_value = False
            worker.snapshot.return_value = Mock(stamp="old", readings={})
            worker.shared.scheduled.side_effect = search_sources.InputsChanging("Index inputs changed")
            self.assertIs(original_search.sync("support", "archive"), False)
            self.assertEqual(worker.shared.scheduled.call_count, 3)
            worker.snapshot.side_effect = search_sources.RevisionChanged("Ambiguous session reading")
            with self.assertRaisesRegex(search_sources.RevisionChanged, "Ambiguous session reading"):
                original_search.sync("support", "archive")


if __name__ == "__main__":
    unittest.main()
