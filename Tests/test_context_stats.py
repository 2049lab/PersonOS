"""Offline checks with fictional accounts, messages and transcript timing."""
from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from datetime import date, datetime, timedelta
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import context_stats as stats

sources = stats.sources
AT = datetime.fromisoformat("2025-02-01T00:00:00+08:00")
OWNER, PEER = sources.digest("fictional"), sources.digest("another")
TERMS = ["Kite", "海港", "a.b"]


def message(key, text="KITE 到了海港", role="user", sender=OWNER, **changes):
    row = {
        "id": key,
        "at": AT.isoformat(),
        "sender": {"id": sender[:32], "name": "Echo"},
        "role": role,
        "message_type": "1",
        "content": [{"type": "text", "text": text}],
    }
    return dict(row, **changes)


def chat(room, *messages):
    return {
        "kind": "conversation",
        "subtype": "chat.im",
        "visibility": "app",
        "thread_id": sources.digest(room + "/"),
        "payload": {"context_info": {"chat_id": room, "topic": ""}, "messages": list(messages)},
    }


def turn(key, ms, *, confirmed=True, text="风筝飞起来了"):
    info = {
        "utterance_id": key,
        "start_ms": ms,
        "end_ms": ms + 3000,
        "speaker_label": "A",
        "speaker_status": "confirmed" if confirmed else "pending",
        "speaker_role_id": "user",
        "speaker_display_name": "user",
    }
    return {
        "role": "user",
        "sender": {"id": "user", "name": "user"},
        "at": (AT + timedelta(milliseconds=ms)).isoformat(),
        "content": [{"type": "text", "text": text}, {"type": "json", "data": info}],
    }


def recording(key, *messages, final=True):
    return {
        "kind": "conversation",
        "subtype": "transcript.ambient",
        "visibility": "domain",
        "metadata": {"recording_id": key, "is_final": final},
        "payload": {"messages": list(messages)},
    }


class ContextStats(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.hi = self.root / "Hi" / OWNER / "Kristal"
        self.voice = self.root / "Sayver" / "example" / "Kristal"
        self.records = {self.hi: [], self.voice: []}
        for folder in self.records:
            folder.mkdir(parents=True)
            self.sql(folder / "kristal.db", """
                CREATE TABLE kristal_items(item_id,version,visibility,updated_at,user_id,owner_app_id);
                INSERT INTO kristal_items VALUES ('sample',1,'app',0,'local','personos');
                CREATE TABLE kristal_permissions(permission_id,level,scope,item_ids,updated_at,user_id);
                INSERT INTO kristal_permissions VALUES ('one','read','eligible','[]',0,'local');
            """)
        self.connected = self.root / "Hi" / "connected"
        self.connected.write_text(OWNER)
        self.progress = self.hi.parent / "progress.sqlite3"
        self.sql(self.progress, "CREATE TABLE eligible(chat, topic); INSERT INTO eligible VALUES ('bay',''),('sea','');")
        self.start = patch.object(sources, "original_items", side_effect=self.records.__getitem__)
        self.reads = self.start.start()
        self.addCleanup(self.start.stop)

    def sql(self, path, script):
        with closing(sqlite3.connect(path)) as db:
            db.executescript(script)

    def samples(self, terms=TERMS, **options):
        class Capture:
            contrast = speech_rate = list

        return stats.report(self.root, Capture, terms, **options)

    def test_visible_hi_authorship_month_literal_terms_and_conflicts(self):
        good = message("mine", "Kite KITE 海港")
        peer = message("theirs", "kitten 海港 axb @kite https://example.org/kite", "participant", PEER)
        self.records[self.hi] = [
            chat("bay", good, peer, good, message("empty", "we sail"), message("literal", "a.b abc"),
                 message("ambiguous"), message("ambiguous", "different"),
                 message("wrong-role", role="participant"), message("spoof", sender=PEER),
                 message("unknown", role="participant", sender=""), message("hidden", withheld=True),
                 message("attachment", message_type="card"), message("old", at="2025-01-31T21:30:00Z"),
                 message("no-zone", at="2025-02-01T00:00:00"),
                 message("redacted", content=[{"type": "text", "text": "kite", "withheld": True}])),
            chat("closed", message("ineligible")),
            dict(chat("sea", message("mismatch")), thread_id=sources.digest("bay/")),
        ]
        rows = self.samples(since=date(2025, 2, 1), until=date(2025, 2, 1))["contrast"]
        self.assertEqual([(month, own, sorted(hits)) for _, month, own, hits in rows], [
            ("2025-02", True, ["kite", "海港"]), ("2025-02", False, ["海港"]),
            ("2025-02", True, []), ("2025-02", True, ["a.b"]),
        ])
        self.connected.unlink()
        self.assertEqual(self.samples()["contrast"], [])

    def test_all_intervals_block_overlaps_but_only_confirmed_final_text_leaves_adapter(self):
        mine = turn("mine", 0)
        fake = turn("fake", 5000)
        fake["sender"]["id"] = "anonymous"
        self.records[self.voice] = [
            recording("first", mine, mine, fake, turn("uncertain", 8000, confirmed=False),
                      turn("edit", 11000), turn("edit", 15000), dict(turn("hidden", 18000), withheld=True)),
            recording("second", turn("provisional", 1000), final=False),
        ]
        report = self.samples([])
        self.assertNotIn("contrast", report)
        self.reads.assert_called_once_with(self.voice)
        intervals = report["speech_rate"]
        self.assertEqual(len(intervals), 6)
        self.assertEqual([s[3] for s in intervals if s[4]], ["风筝飞起来了"])
        self.assertFalse(any(s[3] for s in intervals if not s[4]))
        self.assertTrue(all(s[2] - s[1] == 3000 for s in intervals))
        self.assertEqual(min(s[1] for s in intervals), round(AT.timestamp() * 1000))

    def test_bad_clocks_invalidate_overlap_check(self):
        wrong = turn("other", 5000)
        wrong["at"] = AT.isoformat()
        self.records[self.voice] = [recording("first", turn("initial", 0), wrong)]
        with self.assertRaises(ValueError):
            self.samples([])

    def test_cli_blocks_network_events_and_suppresses_private_diagnostics(self):
        module = self.root / "timem/feature_stats.py"
        module.parent.mkdir()
        module.write_text(
            "import sys\nprint('sample transcript')\nprint('Echo', file=sys.stderr)\n"
            "sys.audit('socket.connect', None, ('example.invalid', 80))\n"
        )
        proc = subprocess.run(
            [sys.executable, "-IB", stats.__file__, "--support", self.root, "--timem-src", self.root],
            check=False, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual((proc.returncode, proc.stdout), (1, ""))
        self.assertIn("PermissionError", proc.stderr)
        self.assertNotIn("Echo", proc.stderr)
        self.assertNotIn("sample transcript", proc.stderr)

    def test_discard_if_account_scope_version_or_permission_changes(self):
        for change in [
            lambda: self.sql(self.voice / "kristal.db", "UPDATE kristal_items SET version=2"),
            lambda: self.sql(self.hi / "kristal.db", "UPDATE kristal_permissions SET level='none'"),
            lambda: self.sql(self.progress, "DELETE FROM eligible WHERE chat='bay'"),
            self.connected.unlink,
        ]:
            def read(folder, update=change):
                if folder == self.voice:
                    update()
                return []

            self.reads.side_effect = read
            with self.assertRaises(PermissionError):
                self.samples()

    @unittest.skipUnless(os.getenv("TIMEM_SRC"), "set TIMEM_SRC to run with the local TiMem checkout")
    def test_real_kernels_on_fictional_inputs(self):
        for room in ("bay", "sea"):
            self.records[self.hi].append(chat(
                room, *(message(room + str(i)) for i in range(10)),
                *(message(room + "peer" + str(i), "kite" if i < 2 else "bird", "participant", PEER)
                  for i in range(10))))
        self.records[self.voice] = [recording("first", turn("a", 0), turn("b", 8000)),
                                    recording("second", turn("c", 2000), final=False)]
        report = stats.report(self.root, stats.features(Path(os.environ["TIMEM_SRC"])), ["Kite"])
        term, = report["contrast"]["terms"]
        self.assertEqual((term["term"], term["matched_ratio"]), ("kite", 5))
        self.assertEqual(report["speech_rate"]["accepted"]["segments"], 1)
        self.assertEqual(report["speech_rate"]["excluded"]["overlap"], 1)
        for private in ("bay", "sea", "first", "Echo", "到了海港", "风筝飞起来了", OWNER):
            self.assertNotIn(private, json.dumps(report, ensure_ascii=False))


if __name__ == "__main__":
    unittest.main()
