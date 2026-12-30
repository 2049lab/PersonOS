"""Exercise read_memory using a disposable library and synthetic source pages."""

from __future__ import annotations

import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/sayver"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import channels
import collect
import mcp
import memory_sync
import project
from test_sayver_sync import Fake


def page(kind, *items, cursor=None):
    return dict(kind=kind, items=list(items), next_cursor=cursor)


def graph(revision, node, cursor=None):
    return page("graph", dict(revision=revision, nodes=[dict(person_id=node)], edges=[]), cursor=cursor)


class MemorySync(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "test.sqlite3"
        self.reopen()
        self.clock = 1700000000
        self.addCleanup(patch.stopall)
        patch.object(memory_sync.time, "time", side_effect=lambda: self.clock).start()
        patch.object(collect, "today", return_value=date(2026, 3, 2)).start()

    def reopen(self):
        self.db = collect.open_store(self.path)
        self.addCleanup(self.db.close)

    def enable(self, *features):
        with self.db:
            collect.mark(self.db, "disabled", sorted(set(channels.GROUPS) - set(features)))

    def run_pages(self, *pages):
        client = Fake(read_memory=list(pages))
        memory_sync.refresh(self.db, client)
        self.assertEqual(client.answers["read_memory"], [])
        self.assertTrue(all(name == "read_memory" for name, _ in client.called))
        return [params for _, params in client.called]

    def test_graph_versions_cover_later_pages_and_survive_restart(self):
        self.enable("relations")
        first = graph("v1", "a", cursor="graph-next")
        calls = self.run_pages(page("people"), first, graph("v1", "b"))
        self.assertEqual(calls[-1], dict(kind="graph", cursor="graph-next"))
        self.db.close()
        self.reopen()
        self.assertEqual(self.run_pages(first), [dict(kind="graph")])
        changed = graph("v2", "a", cursor="fresh")
        with self.assertRaises(mcp.Failure):
            self.run_pages(changed, graph("v3", "oops"))
        with self.assertRaises(mcp.Failure):
            self.run_pages(changed, dict(status="unavailable"))
        self.run_pages(changed, graph("v2", "c"))
        self.assertEqual(self.run_pages(changed), [dict(kind="graph")])
        versions = [v["nodes"][1]["person_id"] for _, v, _ in project.versions(self.db, "graph")]
        self.assertEqual(versions, ["b", "c"])
        self.assertNotIn("graph-next", str(collect.get(self.db, "memory:graph")))

    def test_empty_intermediate_page_and_complete_history_withdrawal(self):
        self.enable("letter")
        current = page("letter", dict(letter="New", revision="now"))
        history = page("letter_history", cursor="opaque")
        old = dict(snapshot_id="s", letter="Old", revision="before")
        self.run_pages(current, history, page("letter_history", old))
        self.assertEqual(self.run_pages(current), [dict(kind="letter")])
        self.clock += memory_sync.RECHECK
        self.run_pages(current, history, page("letter_history", dict(old, letter="Edited", revision="after")))
        self.assertEqual(
            {v["letter"] for _, v, _ in project.versions(self.db, "letter")}, {"New", "Old", "Edited"}
        )
        self.clock += memory_sync.RECHECK
        self.run_pages(current, history, page("letter_history", dict(old, letter=None, revision="gone")))
        self.assertEqual([v["letter"] for _, v, _ in project.versions(self.db, "letter")], ["New"])

    def test_recent_days_and_one_due_archive_per_check(self):
        self.enable("chapter")

        def chapter(level, period):
            return dict(level=level, period=period, title=period)

        old = chapter("day", "2025-10-04")
        month = page("month", chapter("month", "2025-10"))
        year = page("year", chapter("year", "2025"))
        self.run_pages(page("day", old), month, year)
        recent = page("day", chapter("day", "2026-03-01"))
        window = dict(kind="day", start="2026-02-28", end="2026-03-02")
        self.assertEqual(self.run_pages(recent), [window])
        self.assertEqual(len(list(project.cached(self.db, "chapter"))), 4)
        self.clock += memory_sync.RECHECK
        self.assertEqual(self.run_pages(page("day", old)), [dict(kind="day")])
        self.assertEqual(self.run_pages(recent, month), [window, dict(kind="month")])
        self.assertEqual(self.run_pages(recent, year), [window, dict(kind="year")])
        self.assertEqual(self.run_pages(recent), [window])
        with self.assertRaises(mcp.Failure):
            self.run_pages(page("day", old))

    def test_unavailable_and_partial_reads_cannot_forget_prior_versions(self):
        self.enable("life")
        item = dict(event_id="example-name", title="Private", revision="v1")
        self.run_pages(page("life_events", item))
        state = collect.get(self.db, "memory:life_events")
        self.clock += memory_sync.RECHECK
        partial = page("life_events", dict(item, title="Rewrite", revision="v2"), cursor="next")
        with self.assertRaises(mcp.Failure):
            self.run_pages(partial, dict(kind="life_events", items=[]))
        self.assertEqual(collect.get(self.db, "memory:life_events"), state)
        self.run_pages(dict(status="unavailable"))
        self.assertEqual(collect.get(self.db, "unavailable"), ["life_events"])
        self.assertEqual([v["title"] for _, v, _ in project.versions(self.db, "life")], ["Private"])
        self.run_pages(page("life_events", item))
        self.assertEqual(collect.get(self.db, "unavailable"), [])
        with self.db:
            memory_sync.reset(self.db, "life")
            collect.put(self.db, "life", "legacy", [{"title": "Original"}], versions=True)
        state = str(collect.get(self.db, "memory:life_events"))
        self.assertNotIn("example-name", state)
        self.assertNotIn("Private", state)
        self.run_pages(page("life_events"))
        self.assertEqual([key for key, _, _ in project.versions(self.db, "life")], ["legacy"])

    def test_unavailable_collections_rotate_even_with_no_new_checkpoints(self):
        self.enable("profile", "letter")
        portrait = page("portrait", dict(portrait={}))
        letter = page("letter", dict(letter=None))
        self.run_pages(portrait, page("portrait_history"), letter, page("letter_history"))
        self.clock += memory_sync.RECHECK
        blocked = dict(status="unavailable")
        for _ in range(2):
            self.run_pages(portrait, blocked, letter)
            self.clock += 1
            self.run_pages(portrait, letter, blocked)
            self.clock += 1
        self.assertCountEqual(collect.get(self.db, "unavailable"), ["letter_history", "portrait_history"])

    def test_malformed_first_graph_page_cannot_claim_unchanged_revision(self):
        self.enable("relations")
        self.run_pages(page("people"), graph("v1", "first"))
        with self.assertRaises(mcp.Failure):
            self.run_pages(page("graph", {"revision": "v1"}))

    def test_invalid_day_rolls_back_the_entire_collection(self):
        self.enable("chapter")
        one = dict(level="day", period="2026-01-20")
        with self.assertRaises(mcp.Failure):
            self.run_pages(page("day", one, dict(one, level="month")))
        self.assertFalse(list(project.versions(self.db, "chapter")))
        self.assertIsNone(collect.get(self.db, "memory:day"))


if __name__ == "__main__":
    unittest.main()
