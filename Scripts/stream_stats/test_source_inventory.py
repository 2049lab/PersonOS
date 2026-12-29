"""Mock authorized stores. No real sources, transcript text, or identifiers."""
from __future__ import annotations

import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import source_inventory as inventory


def turn(key, text="Tiny boats", **changes):
    return dict({"id": key, "at": "2025-03-10T10:00:00+08:00", "role": "participant",
                 "content": [{"type": "text", "text": text}, {"type": "json", "data": {}}]}, **changes)


def transcript(*turns, room="harbor"):
    return {"visibility": "domain", "kind": "conversation", "subtype": "transcript.meeting",
            "metadata": {"record_type": "meeting_transcript", "meeting_id": room},
            "payload": {"messages": turns}}


def doc(kind, **fields):
    return {"visibility": "app", "kind": "document", "subtype": "doc",
            "metadata": {"record_type": kind, **fields}}


class Inventory(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.archive = self.root / "archive"
        self.feishu = self.root / "Feishu" / "user" / "Kristal"
        self.sayver = self.root / "Sayver" / "user" / "Kristal"
        self.items = {self.feishu: [], self.sayver: [], self.archive: []}
        for folder in self.items:
            folder.mkdir(parents=True)
            (folder / "kristal.db").touch()
        mock = patch.object(inventory.sources, "original_items", side_effect=self.items.__getitem__)
        self.read = mock.start()
        self.addCleanup(mock.stop)

    def test_preserves_distinct_turns_excludes_documents_and_conflicts(self):
        self.items[self.feishu] = [
            transcript(turn("a"), turn("b"), turn("conflict"), turn("hidden", withheld=True),
                       turn("tool", role="tool"), turn("time", at="not-a-date")),
            transcript(turn("a"), turn("conflict", "edit"), turn("two", "船", role="user")),
            transcript(turn("a"), room="second"),
            dict(transcript(turn("other")), withheld=True),
            dict(transcript(turn("other")), visibility="hidden"),
            doc("meeting_summary"), doc("meeting_transcript_source"), doc("meeting"),
        ]
        rows = inventory.feishu(self.root, self.archive)
        self.assertEqual(len(rows), 4)
        self.assertEqual(len({row[1] for row in rows}), 2)
        self.assertTrue(all(row[1] not in ("harbor", "second") and row[3] is True for row in rows))
        self.assertEqual(inventory.survey(self.root, self.archive)["feishu"], {
            "meetings": 2, "chunks": 3, "turns": 4, "summaries": 1, "source_copies": 1, "overviews": 1})

    def test_recordings_use_unique_ids_and_archive_checks_pauses(self):
        def utterances(key, final):
            return {"visibility": "app", "kind": "conversation", "subtype": "transcript.ambient",
                    "metadata": {"record_type": "transcript", "recording_id": key, "is_final": final}}

        self.items[self.sayver] = [
            doc("recording", recording_id="a"), doc("recording", recording_id="b"),
            doc("recording", recording_id="c"), doc("event", recording_id="unknown"),
            utterances("a", True), utterances("a", True), utterances("b", False),
            dict(utterances("c", True), withheld=True),
        ]
        self.items[self.archive] = [doc("clip", channel="browser", id="one"),
                                    doc("upload", channel="files", id="two")]
        with closing(sqlite3.connect(self.root / "PersonOS.sqlite3")) as db:
            db.executescript("CREATE TABLE policy(key,value); INSERT INTO policy VALUES ('files','off');")
        counts, rows = inventory.collect(self.root, self.archive)
        self.assertEqual(self.read.call_count, 3)
        self.assertEqual(rows, [])
        self.assertEqual(counts["sayver"], {"recordings": 3, "transcribed": 2, "final": 1, "without_transcript": 1})
        self.assertEqual(counts["archive"], {"browser": 1, "files": 0})
        self.assertTrue(all(type(n) is int for source in counts.values() for n in source.values()))

    def test_reference_indexes_are_not_personal_inputs(self):
        from library_docs import documents
        # A stale import pointer must not even be required to build the report.
        store = self.root / "Kristal"
        store.mkdir()
        for collection in ("knowledge", "course", "records"):
            (store / (collection+".json")).write_text("broken")
        self.assertEqual(list(documents(self.root, self.archive)), [])
        self.assertEqual(inventory.feishu(self.root, self.archive), [])
        self.read.assert_called_once_with(self.feishu)

    def test_material_is_not_opened_as_an_activity_document(self):
        from library_docs import documents
        book = self.root / "book"
        rows = [("course", book, None), ("knowledge", book, None), ("REDoc", self.archive, {"a"})]
        self.items[self.archive] = [dict(doc("doc"), external_id=key, occurred_at="2025-03-10T09:00:00Z",
            payload={"title": "Demo", "content": []}) for key in ("a", "b")]
        with patch.object(inventory.sources, "libraries", return_value=rows):
            [(name, records)] = list(documents(self.root, self.archive))
        self.assertEqual((name, len(records)), ("REDoc", 1))
        self.read.assert_called_once_with(self.archive)

    def test_skip_imports_in_signature_only_when_requested(self):
        root = self.root / "empty"
        folder = root / "Kristal"
        folder.mkdir(parents=True)
        def stamp(**opts):
            return inventory.sources.signature(root, root/"no-library", root/"no-media", **opts)
        original = stamp()
        (folder / "course.json").write_text("broken")
        self.assertEqual(stamp(include_collections=False), original)
        with self.assertRaises(ValueError):
            stamp()


if __name__ == "__main__":
    unittest.main()
