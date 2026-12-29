"""Regression checks for reversible, binary selection on synthetic Sayver data."""

from __future__ import annotations

import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from itertools import product
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/sayver"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import channels
import collect
import main
import mcp
import project
import publish
from test_sayver_sync import Fake


class Options(unittest.TestCase):
    def setUp(self):
        self.path = tempfile.TemporaryDirectory()
        self.addCleanup(self.path.cleanup)
        self.db = collect.open_store(Path(self.path.name).resolve() / "test.sqlite3")
        self.addCleanup(self.db.close)
        collect.mark(self.db, "disabled", [])  # An existing install with all switches on.
        collect.mark(self.db, "first", "1970-01-01")
        collect.mark(self.db, "account", "c" * 64)
        self.addCleanup(patch.stopall)
        patch.object(channels, "STATE", Path(self.path.name).resolve()).start()
        patch.object(channels, "ROOT", Path(self.path.name).resolve()).start()
        patch.object(publish, "STATE", Path(self.path.name).resolve()).start()
        patch.object(publish, "ROOT", Path(self.path.name).resolve()).start()

    def event(self):
        params = dict(event_id="e", recording_id="r")
        remote = dict(
            **params,
            summary="Meeting",
            title="Meeting",
            started_at=1000,
            summary_partial=False,
            todos=[dict(todo_id="t", text="private-task", completed=False)],
            todos_partial=True,
        )
        collect.save_events(self.db, [remote])

    def switch(self, **values):
        with self.db:
            channels.apply(self.db, values)
            publish.publish(self.db)

    def grouped(self, **values):
        self.switch(**channels.expand(self.db, values))

    def test_fresh_and_previous_selections(self):
        with collect.open_store(Path(self.path.name) / "fresh") as fresh:
            self.assertEqual(channels.scopes(fresh), {"events:read"})
        self.switch(profile=False, activities=False, todo=False)
        options = channels.group_choices(self.db)
        self.assertEqual(
            [r["id"] for r in options if not r["extra"]],
            ["content", "audio", "memory", "relations", "letter"],
        )
        self.assertEqual([r["id"] for r in options if r["extra"]], ["todo", "clips"])
        self.assertEqual({r["id"] for r in options if r["partial"]}, {"memory", "content"})
        self.grouped(letter=False)
        self.assertEqual(channels.disabled(self.db), {"profile", "activities", "todo", "letter"})
        self.grouped(memory=True)
        self.assertEqual(channels.disabled(self.db), {"activities", "todo", "letter"})
        self.grouped(memory=False, letter=True)
        self.assertEqual(channels.disabled(self.db), {"activities", "todo", "profile", "life", "chapter"})
        self.assertTrue(channels.enabled(self.db, "shared"))

    def test_audio_and_content_independent(self):
        collect.put(
            self.db,
            "recording",
            "r",
            dict(recording_id="r", title="private-title", started_at=1000, duration_ms=4000),
        )
        self.event()
        self.grouped(audio=False, todo=False)
        self.assertTrue(channels.enabled(self.db, "transcript"))
        self.grouped(audio=True, content=False)
        self.assertEqual([r["kind"] for r in project.all_rows(self.db)], ["recording"])
        self.assertNotIn("title", next(project.cached(self.db, "recording"))[1])
        self.grouped(audio=False)
        self.assertFalse(project.all_rows(self.db))
        self.grouped(content=True)
        self.assertEqual(next(project.cached(self.db, "recording"))[1]["title"], "private-title")
        self.assertEqual(channels.disabled(self.db), {"audio", "todo"})

    def test_legacy_recording_off_does_not_enable_playback(self):
        collect.mark(self.db, "disabled", ["recording", "transcript"])
        self.assertFalse(channels.enabled(self.db, "segments"))
        self.grouped(content=True)
        self.assertEqual(channels.disabled(self.db), {"audio"})
        self.grouped(**dict.fromkeys(channels.SECTIONS, False))
        self.assertEqual(channels.disabled(self.db), set(channels.GROUPS))

    def test_every_grouped_selection_round_trips(self):
        for states in product((False, True), repeat=len(channels.SECTIONS)):
            expected = dict(zip(channels.SECTIONS, states))
            with self.subTest(enabled=expected):
                changes = channels.expand(self.db, expected)
                off = channels.selection(self.db, changes)
                collect.mark(self.db, "disabled", sorted(off))
                choices = channels.group_choices(self.db)
                self.assertEqual({c["id"]: c["enabled"] for c in choices}, expected)
                self.assertFalse(any(c["partial"] for c in choices))
                self.assertEqual(
                    channels.enabled(self.db, "recording"), expected["audio"] or expected["content"]
                )
                self.assertEqual(channels.enabled(self.db, "segments"), expected["audio"])
                self.assertEqual(channels.enabled(self.db, "scene"), expected["content"])
                self.assertEqual(channels.enabled(self.db, "current"), expected["memory"])
                self.assertEqual(channels.enabled(self.db, "shared"), expected["relations"])

    def test_only_selected_memory_kinds_are_requested(self):
        for key, kinds in channels.MEMORY.items():
            self.grouped(**{k: k == key for k in channels.MEMORY})
            c = Fake(
                read_memory=[
                    dict(kind=k, items=[dict(nodes=[], edges=[])] if k == "graph" else [], next_cursor=None)
                    for k in kinds
                ]
            )
            collect.memories(self.db, c)
            self.assertEqual([p["kind"] for _, p in c.called], list(kinds))

    def test_controls_cover_every_public_read_scope(self):
        options = channels.group_choices(self.db)
        leaves = [item for row in options for item in row["children"] or [row]]
        self.assertEqual({item["id"] for item in leaves}, set(channels.GROUPS) - {"recording"})
        self.assertEqual(len(leaves), 11)
        self.assertEqual(
            {item["scope"] for item in leaves},
            {
                "events:read",
                "activity:read",
                "transcripts:read",
                "audio:read",
                "portrait:read",
                "timeline:read",
                "relationships:read",
                "letters:read",
                "sounds:read",
                "todos:read",
            },
        )
        self.assertEqual({t for item in leaves for t in item["tools"]}, set(mcp.TOOLS) - {"search"})
        with self.assertRaises(ValueError):
            channels.expand(self.db, {"content": True, "event": False})
        with self.assertRaises(ValueError):
            channels.expand(self.db, {"recording": True})

    def test_individual_controls_round_trip(self):
        keys = sorted(set(channels.GROUPS) - {"recording"})
        for bits in product((False, True), repeat=len(keys)):
            wanted = dict(zip(keys, bits))
            updates = channels.expand(self.db, wanted)
            off = channels.selection(self.db, updates)
            collect.mark(self.db, "disabled", sorted(off))
            rows = channels.group_choices(self.db)
            result = {item["id"]: item["enabled"] for row in rows for item in row["children"] or [row]}
            self.assertEqual(result, wanted)
            self.assertEqual(
                channels.scopes(self.db),
                {item["scope"] for row in rows for item in row["children"] or [row] if wanted[item["id"]]},
            )
            self.assertEqual(channels.enabled(self.db, "recording"), wanted["transcript"] or wanted["audio"])
            self.assertEqual(channels.enabled(self.db, "scene"), wanted["activities"])
            self.assertEqual(channels.enabled(self.db, "fact"), wanted["life"])

    def test_missing_authorization_does_not_block_other_groups(self):
        c = Fake(
            list_days=[dict(days=[], next_cursor=None)],
            read_memory=[dict(kind=k, items=[], next_cursor=None) for k in ("letter", "letter_history")],
        )
        c.tools = {"list_days", "read_records", "read_memory"}
        c.scopes = {"events:read", "letters:read"}
        c.inputs = {
            "read_records": {"kind": {"enum": ["events"]}},
            "read_memory": {"kind": {"enum": ["letter", "letter_history"]}},
        }
        collect.mark(self.db, "mcp_capabilities", channels.connection(c))
        collect.library(self.db, c)
        collect.memories(self.db, c)
        self.assertEqual([a.get("kind", n) for n, a in c.called], ["list_days", "letter", "letter_history"])
        options = channels.group_choices(self.db)
        self.assertEqual(
            {item["id"] for row in options for item in row["children"] or [row] if item["available"]},
            {"event", "letter"},
        )

    def test_raw_transcript_without_event_titles_or_scenes(self):
        record = dict(recording_id="r", title="hidden", started_at=1000, duration_ms=4000)
        collect.put(self.db, "recording", "r", record)
        self.event()
        self.grouped(event=False, todo=False, activities=False, audio=False)
        self.assertTrue(channels.enabled(self.db, "transcript"))
        self.assertNotIn("title", next(project.cached(self.db, "recording"))[1])
        c = Fake(read_transcript=[dict(status="pending")])
        collect.save_recording(self.db, c, record)
        self.assertNotIn("title", next(project.cached(self.db, "recording"))[1])
        self.assertEqual([r["kind"] for r in project.all_rows(self.db)], ["recording"])
        self.assertEqual(
            channels.scopes(self.db) & {"transcripts:read", "events:read", "activity:read", "audio:read"},
            {"transcripts:read"},
        )

    def test_reenable_titles_in_either_order(self):
        collect.put(
            self.db, "recording", "r", dict(recording_id="r", title="old", started_at=1000, duration_ms=4000)
        )
        for first, second in [
            ({"event": False}, {"audio": False, "transcript": False}),
            ({"audio": False, "transcript": False}, {"event": False}),
        ]:
            self.grouped(**first)
            self.grouped(**second)
            self.grouped(**dict.fromkeys(first, True))
            self.grouped(**dict.fromkeys(second, True))
            self.assertEqual(next(project.cached(self.db, "recording"))[1]["title"], "old")

    def test_history_routes_letters_separately(self):
        self.grouped(relations=False, life=False, chapter=False)

        def page(kind, items):
            return dict(kind=kind, items=items, next_cursor=None)

        snap = dict(snapshot_id="s", as_of="2026-01-01", letter="private-letter")
        c = Fake(
            read_memory=[
                page("portrait", [dict(portrait={"core": "A"})]),
                page("portrait_history", [dict(portrait={"core": "A"}, as_of="2026-01-01")]),
                page("letter", [snap]),
                page(
                    "letter_history", [snap, dict(snap, snapshot_id="t", as_of="2025-12-30", letter="older")]
                ),
            ]
        )
        collect.memories(self.db, c)
        self.assertEqual(len([r for r in project.all_rows(self.db) if r["kind"] == "letter"]), 2)
        self.grouped(letter=False)
        self.assertTrue(list(project.versions(self.db, "profile")))
        self.assertFalse(list(project.versions(self.db, "letter")))
        self.assertFalse(self.db.execute("SELECT 1 FROM cache WHERE body LIKE '%private-letter%'").fetchall())

    def test_todo_exclusion_while_event_updates_and_after_restart(self):
        collect.put(
            self.db, "todo", "t", dict(updated_at=1000, text="private-task", completed=False), versions=True
        )
        self.event()
        self.switch(todo=False)
        self.event()
        self.assertEqual([r["kind"] for r in project.all_rows(self.db)], ["event"])
        for t in ("cache", "snapshots"):
            self.assertFalse(
                self.db.execute("SELECT 1 FROM " + t + " WHERE body LIKE '%private-task%'").fetchall()
            )
        with collect.open_store(Path(self.path.name).resolve() / "test.sqlite3") as reopened:
            self.assertFalse(channels.enabled(reopened, "todo"))
        self.switch(todo=True)
        self.assertCountEqual([r["kind"] for r in project.all_rows(self.db)], ["event", "todo"])

    def test_confirmed_withdrawal_unpublishes_event(self):
        collect.mark(self.db, "disabled", channels.DEFAULT_DISABLED)
        event = dict(
            event_id="e", recording_id="r", started_at=1000, ended_at=3000, revision=1, edit_revision=0
        )
        c = Fake(
            list_days=[
                dict(days=[dict(day="1970-01-01", events=1)], next_cursor=None),
                dict(days=[], next_cursor=None),
            ],
            read_records=[
                dict(kind="events", items=[event], next_cursor=None),
                dict(
                    kind="events",
                    items=[dict(event, title="Title", summary="Full", summary_partial=False)],
                    unavailable_ids=[],
                    next_cursor=None,
                ),
                dict(kind="events", items=[], next_cursor=None),
                dict(kind="events", items=[], unavailable_ids=["e"], next_cursor=None),
            ],
        )
        with patch.object(collect, "today", return_value=collect.START):
            collect.library(self.db, c)
            self.assertTrue(publish.publish(self.db))
            self.assertEqual([r["kind"] for r in project.all_rows(self.db)], ["event"])
            self.assertTrue(c.called[1][1]["versions_only"])
            self.assertEqual(c.called[2][1]["event_ids"], ["e"])
            self.assertFalse(c.called[2][1]["include_scenes"])
            collect.library(self.db, c)
        self.assertEqual(c.called[-1][1]["event_ids"], ["e"])
        self.assertTrue(publish.publish(self.db))
        self.assertFalse(project.all_rows(self.db))
        path = next((publish.ROOT / "Sayver").glob("*/Kristal/kristal.db"))
        with closing(sqlite3.connect(path)) as store:
            self.assertEqual(store.execute("SELECT count(*) FROM kristal_items").fetchone()[0], 0)

    def test_disable_everything_avoids_network(self):
        collect.mark(self.db, "initial", 1)
        collect.mark(self.db, "disabled", [])  # An existing install with all switches on.
        collect.mark(self.db, "first", "2026-01-01")
        collect.mark(self.db, "grant", ["example.org", "localhost", 1])
        self.switch(**dict.fromkeys(channels.GROUPS, False))
        client = Fake()
        main.update(self.db, client)
        self.assertFalse(client.called)
        self.assertEqual(project.all_rows(self.db), [])

    def test_scenes_and_events_can_be_selected_separately_with_both_grants(self):
        for selected in ("event", "activities"):
            self.grouped(content=False, audio=False, clips=False, todo=False)
            self.grouped(**{selected: True})
            kind = "events" if selected == "event" else "scenes"
            c = Fake(
                list_days=[dict(days=[{"day": "1970-01-01", "events": 2}], next_cursor=None)],
                read_records=[dict(kind=kind, items=[], next_cursor=None)],
            )
            collect.library(self.db, c)
            self.assertEqual([k for k, _ in c.called], ["list_days", "read_records"])
            self.assertEqual(c.called[-1][1]["kind"], kind)
            if selected == "event":
                self.assertTrue(c.called[-1][1]["versions_only"])
                self.assertNotIn("include_scenes", c.called[-1][1])

    def test_arg_validation_and_dependencies(self):
        for bad in (dict(typo=True), dict(todo="yes"), dict(recording=False, transcript=True)):
            with self.assertRaises(ValueError):
                channels.apply(self.db, bad)
        self.assertTrue(channels.enabled(self.db, "todo"))
        self.switch(recording=False)
        self.assertFalse(channels.enabled(self.db, "transcript"))


if __name__ == "__main__":
    unittest.main()
