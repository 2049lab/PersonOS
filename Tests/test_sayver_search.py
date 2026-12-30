"""Point lookups are explicit and have no effect on the archive or its checkpoints."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from contextlib import closing, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/sayver"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import collect
import main
import mcp
import playback
import project
from test_sayver_sync import Fake


def page(*rows, cursor=None):
    return dict(items=list(rows), timezone="Asia/Shanghai", next_cursor=cursor)


EVENT = dict(kind="events", started_at=1000, recording_id="r", event_id="e", field="title", snippet="Meet")
SPEECH = dict(
    kind="transcripts",
    started_at=1200,
    recording_id="r",
    utterance_id="u",
    start_ms=200,
    end_ms=300,
    transcript_version=4,
    snippet="Lets meet",
)


class Search(unittest.TestCase):
    def setUp(self):
        self.tmp = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(self.tmp)
        self.enterContext(patch.object(mcp, "STATE", self.root))
        self.db = self.enterContext(closing(collect.open_store(self.root / "progress.sqlite3")))
        self.client = Fake()
        self.client.tools.add("search")
        self.client.calls = 0
        collect.mark(self.db, "grant", collect.binding(self.client))
        collect.mark(self.db, "disabled", ["todo"])
        self.db.commit()
        self.enterContext(patch.object(mcp, "Client", return_value=self.client))
        self.enterContext(
            patch.object(main, "report_error", side_effect=AssertionError("changed sync status"))
        )

    def cli(self, *args):
        out = StringIO()
        with patch.object(sys, "argv", ["personos-sayver", "search", *args]), redirect_stdout(out):
            main.main()
        return json.loads(out.getvalue())

    def reject(self, *args):
        with patch.object(sys, "stderr", StringIO()) as err, self.assertRaises(SystemExit):
            self.cli(*args)
        return err.getvalue()

    def test_search_follow_empty_page_then_open_exact_source_without_sync_or_audio(self):
        self.client.answers["search"] = [page(cursor="opaque.A"), page(EVENT, SPEECH, cursor="opaque.B")]
        collect.put(self.db, "recording", "r", dict(recording_id="r", started_at=1000))
        collect.put(
            self.db, "event", "e", dict(recording_id="r", event_id="e", title="Meet", started_at=1000)
        )
        collect.put(
            self.db,
            "transcript",
            "r",
            dict(version=4, rows=[dict(text="Lets meet", start_ms=200, end_ms=300)]),
        )
        self.db.commit()
        (self.root / "index.html").touch()
        before = list(self.db.iterdump())
        result = self.cli(" Meet ", "--start", "2026-01-31", "--end", "2026-02-02", "--limit", "2")
        self.assertEqual(result["next_cursor"], "opaque.B")
        self.assertEqual(
            self.client.called,
            [
                ("search", dict(query="Meet", start="2026-01-31", end="2026-02-02", limit=2)),
                (
                    "search",
                    dict(query="Meet", start="2026-01-31", end="2026-02-02", limit=2, cursor="opaque.A"),
                ),
            ],
        )
        event, speech = result["items"]
        self.assertEqual(event["read"]["arguments"]["event_id"], "e")
        self.assertTrue(event["local_url"].endswith("#" + project.digest("event/e")[:24]))
        self.assertTrue(speech["local_url"].endswith("#" + project.digest("recording/r")[:24] + "@200"))
        self.assertEqual(
            speech["read"],
            dict(
                name="read_transcript",
                arguments=dict(recording_id="r", start_ms=200, end_ms=300, expected_version=4),
            ),
        )
        self.assertIn(playback.recording_key("r"), speech["play"])
        self.assertEqual(speech["at"], "1970-01-01T08:00:01.200+08:00")
        self.assertEqual(before, list(self.db.iterdump()))

    def test_instant_uses_the_connection_zone(self):
        self.client.zone = "America/New_York"
        collect.mark(self.db, "timezone", self.client.zone)
        self.db.commit()
        self.client.answers["search"] = [dict(page(EVENT), timezone=self.client.zone)]
        self.assertEqual(self.cli("meet")["items"][0]["at"], "1969-12-31T19:00:01.000-05:00")

    def test_single_scope_and_local_switch_are_both_enforced(self):
        collect.mark(self.db, "disabled", ["transcript", "activities", "todo"])
        self.db.commit()
        self.client.answers["search"] = [page(EVENT)]
        result = self.cli("meet", "--cursor", "opaque")
        self.assertEqual(
            self.client.called[0][1], dict(query="meet", kind="events", limit=10, cursor="opaque")
        )
        self.assertFalse(result["items"][0]["read"]["arguments"]["include_scenes"])
        self.assertNotIn("local_url", result["items"][0])
        self.assertNotIn("play", result["items"][0])
        self.assertIn("disabled", self.reject("meet", "--kind", "transcripts"))
        self.assertEqual(len(self.client.called), 1)
        self.client.scopes = {"transcripts:read"}
        self.assertIn("scope", self.reject("meet"))
        self.assertEqual(len(self.client.called), 1)

    def test_query_validation_and_no_enabled_source_skip_network(self):
        with patch.object(mcp, "Client") as create:
            for args in [
                ("  ",),
                ("x" * 101,),
                ("x", "--end", "2026-01-01"),
                ("x", "--start", "2026-02-30"),
                ("x", "--limit", "51"),
                ("x", "--start", "2026-02-02", "--end", "2026-02-01"),
            ]:
                self.reject(*args)
            collect.mark(self.db, "disabled", ["event", "transcript"])
            self.db.commit()
            self.assertIn("disabled", self.reject("meet"))
            create.assert_not_called()

    def test_wrong_account_foreign_kind_and_cursor_loop_do_not_leak_results(self):
        self.client.subject = "different"
        self.assertIn("account", self.reject("meet"))
        self.assertFalse(self.client.called)
        self.client.subject = "fixture"
        self.client.answers["search"] = [page(SPEECH), page(cursor="x"), page(cursor="x")]
        self.assertIn("invalid", self.reject("meet", "--kind", "events"))
        self.assertIn("cursor", self.reject("meet"))
        self.assertEqual(len(self.client.called), 3)

    def test_stale_transcript_and_no_audio_permission(self):
        self.client.scopes = {"transcripts:read"}
        self.client.answers["search"] = [page(SPEECH)]
        collect.put(self.db, "recording", "r", dict(started_at=1000))
        collect.put(self.db, "transcript", "r", dict(version=100))
        self.db.commit()
        (self.root / "index.html").touch()
        row = self.cli("meet")["items"][0]
        self.assertEqual(self.client.called[0][1]["kind"], "transcripts")
        self.assertNotIn("local_url", row)
        self.assertNotIn("play", row)

    def test_no_result_yet_is_resumable_with_a_bounded_scan(self):
        self.client.answers["search"] = [page(cursor=f"c{i}") for i in range(9)]
        self.assertEqual(self.cli("meet"), page(cursor="c7"))
        self.assertEqual(len(self.client.called), 8)

    def test_actionable_search_errors_never_echo_filters_or_poison_sync(self):
        with patch.object(mcp, "Client") as client:
            self.assertIn("--start", self.reject("meet", "--end", "2026-01-01"))
            client.assert_not_called()
        self.client.answers["search"] = [dict(status="version_changed")]
        msg = self.reject("sensitive-query", "--cursor", "private-position")
        self.assertIn("--cursor", msg)
        self.assertNotIn("sensitive-query", msg)
        self.assertNotIn("private-position", msg)

    def test_untrusted_fields_do_not_become_local_links(self):
        self.client.answers["search"] = [
            page(dict(SPEECH, play="untrusted", local_url="file:///not-local", unknown="noise"))
        ]
        result = self.cli("meet")["items"][0]
        self.assertNotIn("local_url", result)
        self.assertNotIn("play", result)
        self.assertNotIn("unknown", result)

    def test_server_grant_deadline_is_not_access_token_expiry(self):
        self.client.grant_expires_at = 86400
        self.assertEqual(
            main.status(self.db, [], self.client)["grant_expires"], "1970-01-02T08:00:00.000+08:00"
        )


if __name__ == "__main__":
    unittest.main()
