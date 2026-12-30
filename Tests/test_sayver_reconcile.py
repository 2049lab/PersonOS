"""Synthetic MCP version checks across restarts, partial reads, moves and withdrawals."""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from datetime import date, timedelta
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
import reconcile
import view
from test_sayver_sync import Fake

TODAY = date(2026, 3, 1)
ZONE = mcp.source_zone("Asia/Shanghai")


def event(key, days=0, **updates):
    start = reconcile.midnight(TODAY - timedelta(days=days), ZONE)
    return dict(
        dict(
            event_id=key,
            recording_id="r",
            revision=1,
            edit_revision=0,
            started_at=start,
            ended_at=start + 1000,
        ),
        **updates,
    )


def body(item):
    return dict(item, summary="edit " + str(item["edit_revision"]), title="title", summary_partial=False)


def page(rows, kind="events", **args):
    return dict(kind=kind, items=rows, next_cursor=None, **args)


def dates(*rows):
    return dict(days=list(rows), next_cursor=None)


class Source(Fake):
    def __init__(self, rows):
        super().__init__()
        self.events = {r["event_id"]: r for r in rows}
        self.calls = 0

    def call(self, name, **args):
        self.called.append((name, args))
        self.calls += 1
        zone = mcp.source_zone(self.zone)
        if name == "list_days":
            days = sorted(
                {
                    str(collect.day(r["started_at"], zone))
                    for r in self.events.values()
                    if args["start"] <= str(collect.day(r["started_at"], zone)) <= args["end"]
                },
                reverse=True,
            )
            items = [dict(day=d, events=1) for d in days]
        elif name == "read_records" and args["kind"] == "events":
            if "event_ids" in args:
                keys = args["event_ids"]
                assert 1 <= len(keys) <= 100
                found = [self.events[k] for k in keys if k in self.events]
                if args.get("full_text"):
                    assert not args.get("include_scenes")
                    found = list(map(body, found))
                else:
                    assert args["versions_only"]
                return page(found, unavailable_ids=sorted(set(keys) - self.events.keys()))
            assert args["versions_only"] and "full_text" not in args and "include_scenes" not in args
            items = [r for r in self.events.values() if str(collect.day(r["started_at"], zone)) == args["start"]]
        else:
            raise AssertionError((name, args))
        start = int(args.get("cursor", "v0")[1:])
        stop = start + args["limit"]
        result = {"next_cursor": f"v{stop}" if stop < len(items) else None}
        if name == "list_days":
            return dict(result, days=items[start:stop])
        return dict(result, items=items[start:stop], kind="events")

    def full(self):
        return [a["event_ids"] for _, a in self.called if a.get("full_text")]


class Reconcile(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.enterContext(patch.object(collect, "today", return_value=TODAY))
        self.path = self.root / "state"
        self.db = self.enterContext(contextlib.closing(collect.open_store(self.path)))
        for mod in (mcp, channels, view, publish):
            self.enterContext(patch.object(mod, "STATE", self.root))
        for mod in (collect, mcp, channels, publish):
            self.enterContext(patch.object(mod, "ROOT", self.root))
        self.enterContext(patch.object(main, "STATUS", self.root / "status.json"))

    def select(self, *keys):
        with self.db:
            collect.mark(self.db, "disabled", sorted(set(channels.GROUPS) - set(keys)))

    def test_hot_day_edit_and_restart_skip_full_text_and_local_rebuild(self):
        c = Source([event(str(i)) for i in range(205)])
        with contextlib.redirect_stdout(io.StringIO()):
            main.sync(self.db, c)
            self.assertEqual(list(map(len, c.full())), [100, 100, 5])
            c.called.clear()
            self.db.close()
            self.db = self.enterContext(contextlib.closing(collect.open_store(self.path)))
            c.grant["issued"] += 1
            with (
                patch.object(project, "all_rows", side_effect=AssertionError("local rescan")),
                patch.object(publish, "stamp", side_effect=AssertionError("archive rescan")),
                patch.object(collect, "legacy", side_effect=AssertionError("relinked at renewal")),
            ):
                main.sync(self.db, c)
            self.assertFalse(c.full())
            self.assertFalse(json.loads(main.STATUS.read_text())["archive_changed"])
            c.events["77"]["edit_revision"] = 1
            main.sync(self.db, c)
        self.assertEqual(c.full(), [["77"]])
        self.assertEqual(
            next(item["summary"] for key, item, _ in project.cached(self.db, "event") if key == "77"),
            "edit 1",
        )
        self.assertFalse(self.db.execute("SELECT 1 FROM jobs WHERE value LIKE '%cursor%'").fetchone())

    def test_moved_event_is_not_deleted_when_old_date_disappears(self):
        c = Source([event("e")])
        collect.library(self.db, c)
        c.called.clear()
        c.events["e"] = event("e", 45)
        collect.library(self.db, c)
        self.assertTrue(any(a.get("event_ids") == ["e"] and a.get("versions_only") for _, a in c.called))
        self.assertEqual(c.full(), [["e"]])
        self.assertEqual(next(project.cached(self.db, "event"))[1]["started_at"], c.events["e"]["started_at"])

    def test_bounded_rotation_discovers_late_addition_and_empty_date(self):
        c = Source([event(str(i), i) for i in range(110)])
        collect.library(self.db, c)
        c.called.clear()
        collect.library(self.db, c)
        self.assertEqual(len([a for n, a in c.called if n == "read_records"]), 3)
        self.assertEqual(c.called[0][1]["start"], str(TODAY - 2 * collect.DAY))
        self.assertFalse(c.full())
        c.events["old"] = event("old", 115)
        c.events["59"]["revision"] = 2
        del c.events["90"]
        with self.db:
            collect.mark(self.db, "history_due", 0)
        fetched = []
        for _ in range(38):
            c.called.clear()
            collect.library(self.db, c)
            fetched.extend(k for batch in c.full() for k in batch)
            self.assertLessEqual(sum("start" in a and n == "read_records" for n, a in c.called), 6)
            self.assertTrue(
                all(
                    a["limit"] <= 3
                    for n, a in c.called
                    if n == "list_days" and a["start"] == str(collect.START)
                )
            )
        self.assertCountEqual(fetched, ["59", "old"])
        self.assertSetEqual(collect.existing(self.db, "event"), set(c.events))

    def test_offline_catchup_then_return_to_normal_window(self):
        c = Source([])
        collect.library(self.db, c)
        c.events["between"] = event("between", -5)
        with patch.object(collect, "today", return_value=TODAY + 8 * collect.DAY):
            collect.library(self.db, c)
            self.assertEqual(c.full(), [["between"]])
            c.called.clear()
            collect.library(self.db, c)
            self.assertEqual(c.called[0][1]["start"], str(TODAY + 6 * collect.DAY))
            self.assertFalse(c.full())

    def test_bad_batches_do_not_advance_or_withdraw(self):
        item = event("e")
        initial = Source([item])
        collect.library(self.db, initial)
        for answers in (
            [page([])],
            [page([], unavailable_ids=[])],
            [page([item], unavailable_ids=["e"])],
            [page([item], unavailable_ids=[], partial=True)],
            [page([item], unavailable_ids=["other"])],
            [dict(page([], unavailable_ids=["e"]), next_cursor="n"), page([], unavailable_ids=[])],
        ):
            with self.subTest(answers=answers):
                c = Fake(list_days=[dates()], read_records=[page([]), *answers])
                with (
                    self.assertRaises(mcp.Failure),
                    patch.object(collect, "today", return_value=TODAY + collect.DAY),
                ):
                    collect.library(self.db, c)
                self.assertEqual(collect.get(self.db, "dated:event"), str(TODAY))
                self.assertEqual(collect.existing(self.db, "event"), {"e"})

    def test_empty_history_page_continues_and_never_stores_page_tokens(self):
        self.select("event")
        c = Source([event("e", 60)])
        collect.library(self.db, c)
        collect.mark(self.db, "history_due", 0)
        c = Fake(
            list_days=[
                dates(),
                dict(days=[], next_cursor="opaque"),
                dates(dict(day=str(TODAY - 60 * collect.DAY), events=1)),
            ],
            read_records=[page([event("e", 60)])],
        )
        collect.library(self.db, c)
        self.assertEqual(c.called[2][1]["cursor"], "opaque")
        self.assertFalse(self.db.execute("SELECT 1 FROM jobs WHERE value LIKE '%opaque%'").fetchone())

    def test_changed_visibility_cannot_reuse_unreadable_transcript(self):
        self.select("recording", "transcript")
        r = dict(
            started_at=reconcile.midnight(TODAY, ZONE),
            duration_ms=1,
            recording_id="r",
            transcript_status="ready",
            transcript_revision="a",
            transcript_version=1,
            revision=1,
        )
        c = Fake(
            list_days=[dates(dict(day=str(TODAY), recordings=1))] * 2,
            read_records=[page([r], "recordings"), page([dict(r, transcript_revision="b")], "recordings")],
            read_transcript=[
                dict(
                    status="ready",
                    transcript_revision="a",
                    transcript_version=1,
                    columns=["start_ms", "end_ms", "text"],
                    rows=[[0, 1, "old"]],
                    next_cursor=None,
                ),
                dict(status="unavailable"),
            ],
        )
        collect.library(self.db, c)
        collect.library(self.db, c)
        self.assertFalse(collect.existing(self.db, "transcript"))

    def test_concurrent_edit_and_incomplete_page_abort(self):
        item = event("e")
        for responses in (
            [page([item]), page([body(dict(item, revision=2))], unavailable_ids=[])],
            [page([item]), page([dict(body(item), summary_partial=True)], unavailable_ids=[])],
            [dict(page([item]), next_cursor="a"), dict(status="unavailable")],
            [dict(page([]), next_cursor="a"), dict(status="unavailable")],
        ):
            c = Fake(list_days=[dates(dict(day=str(TODAY), events=1))], read_records=responses)
            with self.assertRaises(mcp.Failure):
                collect.library(self.db, c)
            self.assertFalse(collect.existing(self.db, "event"))
            self.assertIsNone(collect.get(self.db, "dated:event"))

    def test_review_change_and_recording_disappearance(self):
        self.select("recording", "transcript")
        r = dict(
            started_at=reconcile.midnight(TODAY, ZONE),
            duration_ms=50,
            recording_id="r",
            transcript_status="ready",
            transcript_revision="visible",
            transcript_version=1,
            revision=3,
        )

        def record(data):
            return page([data], "recordings")

        c = Fake(
            list_days=[dates(dict(day=str(TODAY), recordings=1))] * 3 + [dates()],
            read_records=[
                record(r),
                record(dict(r, revision=4)),
                record(dict(r, revision=4, transcript_status="review_pending")),
                page([], "recordings"),
                page([], "recordings", unavailable_ids=["r"]),
            ],
            read_transcript=[
                dict(
                    status="ready",
                    transcript_revision="visible",
                    transcript_version=1,
                    columns=["start_ms", "end_ms", "text"],
                    rows=[[0, 1, "safe"]],
                    next_cursor=None,
                )
            ],
        )
        for _ in range(2):
            collect.library(self.db, c)
        self.assertEqual(sum(n == "read_transcript" for n, _ in c.called), 1)
        self.assertEqual(collect.existing(self.db, "transcript"), {"r"})
        collect.library(self.db, c)
        self.assertFalse(collect.existing(self.db, "transcript"))
        collect.library(self.db, c)
        self.assertFalse(collect.existing(self.db, "recording"))
        self.assertEqual(c.called[-1][1]["recording_ids"], ["r"])
        self.assertFalse(self.db.execute("select 1 from queue").fetchone())

    def test_pending_old_recording_gets_an_id_recheck(self):
        self.select("recording", "transcript")
        r = dict(
            started_at=reconcile.midnight(TODAY - 40 * collect.DAY, ZONE),
            duration_ms=50,
            recording_id="r",
            transcript_status="pending",
            transcript_version=None,
            revision=1,
        )
        c = Fake(
            list_days=[dates(dict(day=str(collect.day(r["started_at"], ZONE)), recordings=1)), dates()],
            read_records=[page([r], "recordings"), page([r], "recordings", unavailable_ids=[])],
        )
        collect.library(self.db, c)
        self.db.execute("UPDATE queue SET checked=0")
        collect.library(self.db, c)
        self.assertEqual(c.called[-1][1]["recording_ids"], ["r"])
        self.assertFalse(any(n == "read_transcript" for n, _ in c.called))

    def test_todo_overlap_ties_and_scheduled_id_check(self):
        self.select("todo")
        a = dict(todo_id="a", updated_at=300000, revision=1, text="a", completed=False)
        b = dict(a, todo_id="b", text="b")
        edit = dict(b, completed=True, updated_at=300001, revision=2)
        c = Fake(
            list_todos=[
                dict(todos=[a, b], next_cursor=None),
                dict(todos=[a], next_cursor="more"),
                dict(status="unavailable"),
                dict(todos=[a, b], next_cursor="tie"),
                dict(todos=[b, edit], next_cursor=None),
                dict(todos=[edit], next_cursor=None),
                dict(todos=[], next_cursor=None),
            ]
        )
        collect.library(self.db, c)
        with self.assertRaises(mcp.Failure):
            collect.library(self.db, c)
        self.assertEqual(collect.get(self.db, "todo_check")["updated"], 300000)
        self.assertEqual(c.called[-1][1]["cursor"], "more")
        self.assertEqual(c.called[-1][1]["updated_since"], 240000)
        collect.library(self.db, c)
        self.assertEqual(len(list(project.versions(self.db, "todo"))), 3)
        state = collect.get(self.db, "todo_check")
        collect.mark(self.db, "todo_check", dict(state, due=0))
        collect.library(self.db, c)
        self.assertEqual(c.called[-1][1]["todo_ids"], ["a"])
        self.assertEqual(collect.existing(self.db, "todo"), {"b"})

    def test_connection_calendar_survives_restart_and_daylight_saving(self):
        zone = mcp.source_zone("America/New_York")
        sunday = date(2025, 3, 9)
        start = reconcile.midnight(sunday, zone)
        end = reconcile.midnight(sunday + collect.DAY, zone)
        self.assertEqual(end - start, 23 * 3_600_000)
        c = Source([event("e", started_at=end - 1, ended_at=end)])
        c.zone = zone.key
        main.update(self.db, c)
        self.db.close()
        self.db = self.enterContext(contextlib.closing(collect.open_store(self.path)))
        self.assertEqual(collect.archive_zone(self.db), zone)
        self.assertEqual(project.all_rows(self.db)[0]["at"], "2025-03-09T23:59:59.999-04:00")
        self.assertEqual(reconcile.local_dates(self.db, "event", sunday, sunday, zone), {sunday})
        chapter = project.row(zone, "chapter", "d", str(sunday), end, "day", "title", "")
        self.assertEqual(project.document(chapter, zone)["occurred_at"], "2025-03-09T00:00:00-05:00")
        c.zone = "UTC"
        with self.assertRaisesRegex(mcp.Failure, "timezone-changed"):
            main.update(self.db, c)
        self.assertEqual(collect.archive_zone(self.db), zone)

    def test_old_cache_and_inconsistent_page_keep_the_original_calendar(self):
        c = Source([])
        with self.db:
            collect.mark(self.db, "grant", collect.binding(c))
        self.assertEqual(collect.archive_zone(self.db), ZONE)
        c.zone = "UTC"
        with self.assertRaisesRegex(mcp.Failure, "timezone-changed"):
            main.update(self.db, c)
        c = Fake(list_days=[dict(dates(), timezone="UTC")])
        with self.assertRaisesRegex(mcp.Failure, "wrong-timezone"):
            collect.pages(c, "list_days", "days")
        self.assertEqual(collect.archive_zone(self.db), ZONE)

    def test_connection_scope_and_local_selection_are_independent(self):
        c = Source([event("old", 12)])
        main.update(self.db, c)
        with self.db:
            channels.apply(self.db, {"todo": True})
        self.assertEqual(collect.get(self.db, "dated:event"), str(TODAY))
        c.scopes = {"events:read"}
        c.called.clear()
        main.update(self.db, c)
        self.assertEqual([n for n, _ in c.called], ["list_days"])
        self.assertFalse(c.full())
        c.subject = "different"
        with self.assertRaisesRegex(mcp.Failure, "account-mismatch"):
            main.update(self.db, c)
        c.subject = "fixture"
        c.zone = "UTC"
        with self.assertRaisesRegex(mcp.Failure, "timezone-changed"):
            main.update(self.db, c)


if __name__ == "__main__":
    unittest.main()
