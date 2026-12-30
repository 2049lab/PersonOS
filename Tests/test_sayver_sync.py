"""Synthetic checks for the local Sayver collector. No credentials or live data."""

from __future__ import annotations

import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/sayver"))
import channels
import collect
import mcp
import project
import publish


class Fake:
    def __init__(self, **answers):
        self.answers = answers
        self.called = []
        self.grant = dict(
            host="example.org", resource="https://example.org/mcp", client_id="localhost", issued=1
        )
        self.tools = set(mcp.TOOLS)
        self.scopes = {v[0] for v in channels.FEATURES.values()}
        self.subject = "fixture"
        self.zone = "Asia/Shanghai"
        self.inputs = {
            "read_records": {"kind": {"enum": ["events", "recordings", "scenes"]}},
            "read_memory": {"kind": {"enum": [k for kinds in channels.MEMORY.values() for k in kinds]}},
        }

    def call(self, name, **args):
        self.called.append((name, args))
        return self.answers[name].pop(0)


class Sync(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = collect.open_store(Path(self.tmp.name) / "state")
        self.addCleanup(self.db.close)
        collect.mark(self.db, "disabled", ["todo"])

    def test_history_and_revision(self):
        def capture(first):
            collect.put(
                self.db,
                "profile",
                "2024-01-15",
                dict(as_of="2024-01-15", portrait=dict(core=first)),
                versions=True,
            )

        capture("A")
        capture("A")
        with patch.object(collect.time, "time_ns", return_value=2000000000000000000):
            capture("B")
            collect.put(self.db, "current", "current", dict(portrait=dict(core="B")), versions=True)
        rows = list(project.profiles(self.db))
        self.assertEqual([r["at"] for r in rows], ["2024-01-15", "2024-01-15"])
        self.assertNotEqual(rows[0]["id"], rows[1]["id"])
        self.assertEqual(rows[1]["meta"]["changed"], ["底色"])
        self.assertNotEqual(rows[1]["at"], rows[1]["seen"][:10])

    def test_missing_profile_date_does_not_stop_other_resources(self):
        def page(kind, items):
            return dict(kind=kind, items=items, next_cursor=None)

        c = Fake(
            read_memory=[
                page(
                    kind,
                    {
                        "portrait": [dict(portrait=dict(core="A"))],
                        "portrait_history": [dict(portrait=dict(core="A"))],
                        "letter": [dict(letter=None)],
                        "graph": [dict(nodes=[], edges=[], revision="v")],
                    }.get(kind, []),
                )
                for kinds in channels.MEMORY.values()
                for kind in kinds
            ]
        )
        collect.memories(self.db, c)
        rows = list(project.profiles(self.db))
        self.assertEqual([r["kind"] for r in rows], ["profile", "graph"])
        self.assertEqual(rows[0]["precision"], "observed")
        self.assertIsNone(rows[0]["meta"]["as_of"])

    def test_pending_review_withdraws_cached_words(self):
        record = dict(recording_id="r", started_at=200, duration_ms=14)
        collect.put(self.db, "transcript", "r", dict(rows=[{"text": "previous"}]))
        c = Fake(read_transcript=[dict(status="review_pending")])
        collect.save_recording(self.db, c, record)
        self.assertFalse(list(project.cached(self.db, "transcript")))
        self.assertEqual(next(project.recording_rows(self.db))["meta"]["status"], "review_pending")

    def test_grant_rotation_keeps_original_consent_time(self):
        reply = dict(access_token="new", refresh_token="rotated", expires_in=1800)
        grant = dict(
            host="test.example.org",
            resource="https://test.example.org/mcp",
            scopes=["events:read"],
            client_id="local",
            issued=1,
            refresh="test",
        )
        with patch.object(mcp, "send", return_value=reply), patch.object(mcp, "vault") as vault:
            mcp.exchange(grant, grant_type="refresh_token", refresh_token="test")
        self.assertEqual((grant["refresh"], grant["issued"]), ("rotated", 1))
        vault.assert_called_once_with("store", grant)

    def test_snapshot_and_fact_dates(self):
        group = [
            dict(
                title="Topic",
                kind="event-facts",
                blocks=[
                    dict(label="2026-01-01 · 打算", text="plan"),
                    dict(label="2026-02-30 · 发生", text="unknown"),
                ],
            )
        ]
        collect.put(self.db, "life", "x", group, versions=True)
        a, b = project.insights(self.db)
        self.assertEqual((a["basis"], a["at"]), ("打算", "2026-01-01"))
        self.assertEqual((b["precision"], b["at"]), ("observed", b["seen"]))
        self.assertEqual(project.document(b, collect.archive_zone(self.db))["occurred_at"], b["seen"])
        for period, unit in [("2025", "year"), ("2025-03", "month"), ("2025-03-09", "day")]:
            self.assertEqual(project.clock(period, 0, collect.archive_zone(self.db)), (period, unit))

    def test_normal_page_and_loop(self):
        c = Fake(read_memory=[dict(items=[], next_cursor="two"), dict(items=[1], next_cursor=None)])
        self.assertEqual(collect.pages(c, "read_memory"), [1])
        self.assertEqual(c.called[-1][1], dict(cursor="two"))
        with self.assertRaises(mcp.Failure):
            collect.pages(Fake(read_memory=[dict(items=[], next_cursor="loop")] * 2), "read_memory")

    def test_version_changed_mid_transcript(self):
        collect.put(self.db, "transcript", "r", dict(version=1))
        rows = [
            dict(
                status="ready",
                transcript_version=v,
                columns=["text", "start_ms", "end_ms"],
                rows=[["one", 0, 3]],
                next_cursor="page-two" if v == 2 else None,
            )
            for v in (2, 3)
        ]
        c = Fake(read_transcript=rows)
        with self.assertRaises(mcp.Failure):
            collect.save_recording(self.db, c, dict(recording_id="r", transcript_version=2))
        self.assertEqual(next(project.cached(self.db, "transcript"))[1]["version"], 1)
        self.assertEqual(c.called[1][1]["cursor"], "page-two")

    def test_reject_credentials_for_another_resource_before_sending(self):
        with (
            patch.object(
                mcp, "vault", return_value=dict(host="example.org", resource="https://example.org/other")
            ),
            patch.object(mcp, "send") as send,
        ):
            with self.assertRaises(mcp.Reauthorize):
                mcp.Client()
            send.assert_not_called()

    def test_oauth_discovery_rejects_foreign_or_malformed_issuers(self):
        origin = "https://example.org"
        for issuers in (["https://other.example.org/"], [origin + "/extra"], origin, None):
            metadata = dict(resource=origin + "/mcp", authorization_servers=issuers)
            with self.subTest(issuers=issuers), patch.object(mcp, "send", return_value=metadata) as send:
                with self.assertRaisesRegex(mcp.Failure, "unexpected-resource"):
                    mcp.login("example.org", {"events:read"})
                self.assertEqual(send.call_count, 2)

    def test_oauth_uses_only_selected_scopes_and_one_resource(self):
        from contextlib import redirect_stdout
        from io import StringIO
        from threading import Thread
        from urllib.parse import parse_qs, urlsplit
        from urllib.request import urlopen

        origin = "https://example.org"
        expected = "events:read letters:read"
        captured = []
        callbacks = []

        def fake_send(url, data, **kw):
            captured.append((url, data, kw))
            if url.endswith("/.well-known/oauth-authorization-server"):
                return dict(
                    issuer=origin,
                    authorization_endpoint=origin + "/authorize",
                    token_endpoint=origin + "/token",
                    registration_endpoint=origin + "/register",
                    code_challenge_methods_supported=["S256"],
                )
            if data is None:
                return dict(resource=origin + "/mcp", authorization_servers=[origin + "/"])
            if url.endswith("/register"):
                return dict(client_id="test-client", scope=data["scope"])
            return dict(access_token="fixture", refresh_token="test", scope=expected, expires_in=900)

        def open_consent(args, **kw):
            params = parse_qs(urlsplit(args[1]).query)
            self.assertEqual(params["resource"], [origin + "/mcp"])
            self.assertEqual(params["scope"], [expected])

            def callback():
                with urlopen(
                    params["redirect_uri"][0] + "?code=fixture&state=" + params["state"][0], timeout=5
                ) as response:
                    callbacks.append(response.status)

            worker = Thread(target=callback)
            worker.start()
            callbacks.append(worker)

        with (
            patch.object(mcp, "vault") as vault,
            patch.object(mcp, "send", fake_send),
            patch.object(mcp.subprocess, "run", open_consent),
            redirect_stdout(StringIO()),
        ):
            mcp.login("example.org", set(expected.split()))
            callbacks[0].join(6)
            self.assertEqual(callbacks[1], 200)
        self.assertEqual(captured[0][0], origin + "/mcp")
        self.assertEqual(captured[1][0], origin + "/.well-known/oauth-protected-resource/mcp")
        self.assertEqual(captured[3][1]["scope"], expected)
        self.assertEqual(captured[4][1]["resource"], origin + "/mcp")
        self.assertEqual(vault.call_args.args[1]["scopes"], expected.split())

    def test_structured_facts_keep_source_clock_and_mode(self):
        collect.memory_rows(
            self.db,
            "life_events",
            [
                dict(
                    event_id="trip",
                    title="假期",
                    entries=[
                        dict(
                            fact="订车票",
                            day="2026-03-02",
                            mode="planned",
                            mentioned_at="2026-02-13T10:00:00+08:00",
                        )
                    ],
                )
            ],
        )
        collect.memory_rows(
            self.db,
            "people",
            [
                dict(
                    person_id="p",
                    name="小林",
                    shared_experiences=[dict(text="见面", start_at="2026-03-01T18:00:00+08:00")],
                )
            ],
        )
        items = {x["kind"]: x for x in project.insights(self.db)}
        self.assertEqual(items["fact"]["at"], "2026-03-02")
        self.assertEqual(items["fact"]["basis"], "打算")
        self.assertTrue(items["shared"]["at"].startswith("2026-03-01T18:00:00"))

    def test_clock_identity_and_speaker(self):
        data = dict(
            version=2,
            status="processing",
            rows=[
                dict(
                    text="Test",
                    start_ms=2500,
                    end_ms=5000,
                    speaker_display_name="user",
                    speaker_status="confirmed",
                )
            ],
        )
        (chunk,) = project.transcript_chunks("a", 0, "T", data, 0, collect.archive_zone(self.db))
        turn = chunk["payload"]["messages"][0]
        self.assertEqual(turn["role"], "participant")
        self.assertEqual(turn["at"], "1970-01-01T08:00:02.500+08:00")
        self.assertFalse(chunk["metadata"]["is_final"])

    def test_decline_other_account(self):
        with patch.object(collect, "legacy", return_value=("a" * 64, [("2025-09-10", "r")], [])):
            c = Fake(
                read_records=[dict(kind="recordings", items=[dict(recording_id="other")], next_cursor=None)]
            )
            with self.assertRaises(mcp.Failure):
                collect.bind(self.db, c)
        self.assertIsNone(collect.get(self.db, "grant"))

    def test_no_implicit_audio(self):
        collect.mark(self.db, "disabled", sorted(set(channels.GROUPS) - {"audio", "recording"}))
        c = Fake(
            list_days=[dict(days=[dict(day="1970-01-01", recordings=1)], next_cursor=None)],
            read_records=[
                dict(
                    kind="recordings",
                    items=[dict(recording_id="r", started_at=12, duration_ms=4, title="omit")],
                    next_cursor=None,
                )
            ],
        )
        collect.library(self.db, c)
        self.assertEqual([n for n, _ in c.called], ["list_days", "read_records"])
        self.assertNotIn("title", next(project.cached(self.db, "recording"))[1])

    def test_replay_and_shorter_transcript(self):
        try:
            import kristal  # noqa: F401
        except ImportError:
            self.skipTest("Requires PersonOS archive runtime")
        dest = Path(self.tmp.name) / "archive"
        dest.mkdir()
        collect.put(self.db, "recording", "rid", dict(started_at=1000, duration_ms=900))
        for version, n in [(1, 2), (2, 1)]:
            collect.put(
                self.db,
                "transcript",
                "rid",
                dict(
                    version=version,
                    status="ready",
                    rows=[dict(text="example", start_ms=i, end_ms=i + 1) for i in range(n)],
                ),
            )
            rows = project.all_rows(self.db)
            self.assertTrue(publish.revision(self.db, dest, rows))
            self.assertFalse(publish.revision(self.db, dest, rows))
            with closing(sqlite3.connect(dest / "kristal.db")) as db:
                self.assertEqual(
                    db.execute(
                        "SELECT sum(json_array_length(payload,'$.messages')) FROM kristal_items"
                    ).fetchone()[0],
                    n,
                )


if __name__ == "__main__":
    unittest.main()
