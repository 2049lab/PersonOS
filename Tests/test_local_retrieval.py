"""Exercise the public text path with synthetic, versioned evidence only."""

from __future__ import annotations

import runpy
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from types import ModuleType
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Mac/Kristal"), str(ROOT / "Scripts/session_memory")]

import local_passages
import retrieval


def reading():
    return dict(
        id="session", item="source", item_version=7, title="Cedar", summary="A trip",
        summary_refs=["A"], claims=[], signals=[],
        evidence={"A": "Lake", "B": "海边 Z17 日出", "C": "Z178"},
        citations={key: dict(id=key, at="2025-01-01T00:00:00Z") for key in "ABC"},
    )


class PublicRetrieval(unittest.TestCase):
    def test_existing_passage_provider_is_used_automatically(self):
        provider = ModuleType("kristal.starter.passages")
        provider.PassageMemory = object()
        provider.PassageSource = object()
        with patch.dict(sys.modules, {provider.__name__: provider}):
            runtime = runpy.run_path(local_passages.__file__)
        self.assertTrue(runtime["HYBRID"])
        self.assertIs(runtime["PassageMemory"], provider.PassageMemory)
        self.assertIs(runtime["PassageSource"], provider.PassageSource)

    def test_authorized_parts_and_identifiers(self):
        with patch.object(retrieval, "PassageMemory", local_passages.LiteralMemory):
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
        encoder = Mock(installed=True)
        with (TemporaryDirectory() as tmp,
              patch.object(retrieval, "PassageMemory", local_passages.LiteralMemory),
              patch.object(search_sources, "snapshot", return_value=view),
              patch.object(search_sources, "stamp", return_value=view.stamp) as stamp,
              closing(original_search.DesktopSearch(Path(tmp), encoder)) as worker):
            def query(term, version=7, excluded=(), readings=False):
                return worker.call(dict(archive=tmp, term=term, allowed={"source": version}, excluded=excluded,
                                        readings=readings, limit=2))["hits"]

            [hit] = query("pine")
            self.assertEqual((hit["version"], hit["raw"], hit["citations"][0]["offset"]), (7, True, 10))
            self.assertTrue(hit["segment"])
            self.assertEqual(query("pine", version=6), [])
            self.assertEqual(query("pine", excluded=["source"]), [])
            self.assertEqual(query("Z17"), [])
            self.assertEqual(query("Z17", readings=True)[0]["citations"][0]["id"], "B")
            stamp.return_value = "withdrawn"
            self.assertEqual(query("pine"), [])
            self.assertEqual(list(Path(tmp).iterdir()), [])
            encoder.embed.assert_not_called()
            encoder.warm.assert_not_called()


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
