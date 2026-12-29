"""Fictional chronological adjacency and filter barriers."""
from __future__ import annotations

import json
import sqlite3
import sys
import unittest
from contextlib import closing
from datetime import timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_local_inputs as hi
import test_wechat as wx
import turns


class Turns(unittest.TestCase):
    def test_tied_seconds_and_barriers_never_create_pairs(self):
        events = [(t, "room", flag) for t, flag in [
            (1, True), (2, None), (3, True), (4.2, False), (4.8, True), (5, False), (6, True)]]
        result = turns.summarize({"Hi 单聊": events})
        self.assertEqual(result, turns.summarize({"Hi 单聊": events[::-1]}))
        self.assertEqual([result[k] for k in ("candidates", "blocked", "tied", "unplaced", "valid")],
                         [5, 1, 3, 0, 1])
        self.assertEqual(result["gaps"][1]["n"], 1)
        self.assertEqual(result["gaps"][3]["n"], 0)
        self.assertIsNone(result["gaps"][3]["p90"])
        self.assertNotIn("room", json.dumps(result))

    def test_no_cross_source_or_unknown_time_bridging(self):
        masked = [(1, "chat", True), (None, "chat", None), (3, "chat", False)]
        other = [(2, "chat", False), (4, "chat", True), (3, "elsewhere", True)]
        result = turns.summarize({"Hi 单聊": masked, "微信单聊": other})
        self.assertEqual((result["candidates"], result["unplaced"], result["valid"]), (2, 1, 1))
        self.assertEqual(result["gaps"][0]["p50"], 2)
        tags = {t["label"]: (t["hits"], t["total"]) for t in result["tags"]}
        self.assertEqual(tags["本人发出"], (3, 5))
        self.assertEqual(tags["有收有发"], (2, 3))
        self.assertEqual(tags["收发交替"], (1, 1))
        self.assertEqual(turns.summarize({})["valid"], 0)

    def test_bins_are_half_open(self):
        rows = [(t, i, flag) for i, n in enumerate((9, 10, 60, 300, 1800, 86400))
                for t, flag in ((1, True), (1+n, False))]
        gaps = turns.summarize({"微信群聊": rows})["gaps"]
        self.assertEqual(gaps[0]["bins"], [1] * 6)
        self.assertEqual(gaps[2]["n"], 6)
        self.assertEqual(gaps[0]["p50"], 180)
        self.assertEqual(gaps[0]["p90"], 44100)
        self.assertEqual(sum(r["n"] for r in gaps[1:]), gaps[0]["n"])

    def test_unknown_visibility_and_bad_times_only_exclude_affected_room(self):
        fixture = hi.LocalInputs()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()
        later = (hi.AT + timedelta(seconds=4)).isoformat()
        fixture.records[fixture.hi] = [
            hi.chat("bay", 1, hi.message("a"), hi.message("b", withheld=True), hi.message("c", at=later)),
            hi.chat("sea", 1, hi.message("d"), hi.message("e", at=later))]
        seq = {}
        hi.local.read_streams(fixture.root, fixture.archive, im_sequences=seq)
        summary = turns.summarize(seq)
        self.assertEqual((summary["candidates"], summary["unplaced"], summary["valid"]), (2, 1, 1))
        self.assertEqual(summary["gaps"][3]["p50"], 4)

    def test_hi_replays_conflicts_and_nontext(self):
        fixture = hi.LocalInputs()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()

        def message(i, text="kite", **kwargs):
            return hi.message(str(i), text, at=(hi.AT + timedelta(seconds=i)).isoformat(), **kwargs)

        fixture.records[fixture.hi] = [hi.chat("bay", 1,
            message(1), message(1), message(2, "https://example.org", role="participant", sender=hi.OTHER),
            message(3), message(4, message_type=2), message(5), message(6), message(6, "other"),
            message(7), message(8, role="participant", sender=hi.OTHER))]
        seq = {}
        result = hi.local.read_streams(fixture.root, fixture.archive, im_sequences=seq)
        self.assertEqual(result, fixture.read())
        summary = turns.summarize(seq)
        self.assertEqual((summary["blocked"], summary["valid"]), (3, 1))
        self.assertEqual(summary["gaps"][2]["n"], 1)
        self.assertNotIn("kite", repr(seq))

    def test_wechat_uses_mirror_time_and_keeps_link_and_quote_breaks(self):
        fixture = wx.WeChatScope()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()
        with closing(sqlite3.connect(fixture.path)) as db, db:
            db.execute("DELETE FROM messages")
            for i, (category, text) in enumerate([("text", "hello"), ("text", "https://example.org"),
                                                   ("text", "hello"), ("quote", ""), ("text", "hello")]):
                raw = dict(direction=2 if i % 2 == 0 else 1, kind=category, conversationId="d", id=str(9-i),
                           sentAtUnixMs=(i+1)*1000, text=text)
                db.execute("INSERT INTO messages VALUES(?,?,?,?)", ("d", str(9-i), (i+1)*1000, json.dumps(raw)))
        seq = {}
        read = wx.wechat.read(fixture.support, im_sequences=seq)
        self.assertEqual(read, wx.wechat.read(fixture.support))
        summary = turns.summarize(seq)
        self.assertEqual((summary["blocked"], summary["valid"]), (2, 0))
        self.assertEqual(summary["candidates"], sum(summary[k] for k in ("blocked", "tied", "unplaced", "valid")))
        self.assertNotIn("hello", repr(seq))
        self.assertNotIn("'d'", repr(seq))


if __name__ == "__main__":
    unittest.main()
