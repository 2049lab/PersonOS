"""Offline synthetic integration checks for the stream report."""
from __future__ import annotations

import json
import re
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run
from measure import RULES, cooccurrence, describe, equal_counts


class FeatureTest(unittest.TestCase):
    def setUp(self):
        self.events = [(1_700_000_000 + i*86400, str(i % 3), "cedar cedar elm", True)
                       for i in range(9)]
        self.events += [(1_700_000_000 + i*86400, "fixed-room", "hazel", True)
                        for i in range(9)]

    def test_order_independent_and_sparse(self):
        r = describe(self.events, ["hazel"], None)
        self.assertEqual(r, describe(self.events[::-1], ["hazel"], None))
        self.assertEqual(r["words"]["cedar"]["freq"], 18)
        self.assertEqual(r["words"]["cedar"]["n"], 9)
        self.assertEqual(r["words"]["cedar"]["effective"], 3)
        self.assertEqual(r["words"]["hazel"]["rest"], 0)
        self.assertEqual(r["comparisons"], [dict(a="cedar", b="hazel", n=9, gap=2)])
        self.assertEqual(r["clusters"][0]["n"], 9)
        self.assertEqual(r["pairs"][0]["n"], 9)
        self.assertEqual(sum(map(sum, r["heat"])), r["rows"])
        self.assertNotIn("fixed-room", str(r))
        self.assertEqual(describe([], [], None)["words"], {})
        self.assertFalse(equal_counts({}))

    def test_pair_margins_exclude_over_capacity_rows(self):
        words = {"cedar": dict(n=5), "elm": dict(n=4), "oak": dict(n=1)}
        own = [("0", "a", "cedar cedar elm")] * 3
        own.extend([("1", "b", "cedar"), ("2", "c", "cedar elm oak")])
        with patch.dict(RULES, max_terms_per_event=2):
            pairs, skipped = cooccurrence(own, words)
        self.assertEqual(skipped, 1)
        self.assertEqual(pairs, [dict(a="cedar", b="elm", n=3, na=4, nb=3)])

    def test_batch_import_and_exclusion(self):
        rows = [(100, str(i), "orchard", True) for i in range(12)]
        self.assertFalse(describe(rows, [], None)["words"])
        self.assertIn("orchard", describe(rows, [], None, document=True)["words"])
        rows.append((100, "0", "unknownperson", False))
        r = describe(rows, ["orchard"], lambda seq, limit: {"total": len(list(seq))})
        self.assertEqual(r["matched"], {"total": 13})
        self.assertNotIn("unknownperson", str(r))
        self.assertEqual(r["rows"], 12)

    def test_boundaries(self):
        for term in ["", "aa bb", "x", "<script>"]:
            with self.assertRaises(ValueError):
                describe(self.events, [term], None)
        for mark in [None, 0, "false"]:
            with self.assertRaises(ValueError):
                describe([(0, "key", "pine", mark)], [], None)

    def test_isolation_and_native_agent_shape(self):
        api = SimpleNamespace(contrast=None)
        messages = [(1, "sdk", "git status", True), (2, "sdk", "read /tmp/t.py?", True)]
        a = run.one("agent", messages, [], api)
        b = run.one("prompt", messages, [], api)
        self.assertEqual(a["rows"], 2)
        self.assertEqual(a["words"], b["words"])
        self.assertGreater(len(a["tags"]), len(b["tags"]))
        self.assertEqual(a["tags"][0]["hits"], 1)
        self.assertEqual(a["tags"][1]["hits"], 1)
        self.assertEqual(a["tags"][2]["hits"], 1)
        self.assertNotIn("/tmp/", str(a))

    def test_titles_are_not_counted_twice(self):
        docs = [(1, "a", "海水", "# 海水\n潮水上升"),
                (2, "b", "海水", "海水与淡水"),
                (3, "c", "reef", "reef\n海水"),
                (4, "d", "", "reef")]
        result = run.title_body_counts(docs, {"海水": {}, "reef": {}})
        self.assertEqual(result["海水"], dict(body=2, both=1))
        self.assertEqual(result["reef"], dict(body=0, both=0))

    def test_atomic_and_escaped(self):
        with tempfile.TemporaryDirectory() as d:
            target = Path(d) / "local.html"
            data = {"activity": {"</script><script>alert(0)</script>": 1}}
            run.write_report(data, target)
            a = target.read_bytes()
            self.assertNotIn(b"</script><script>alert", a)
            self.assertEqual(0o600, target.stat().st_mode & 0o777)
            payload = re.search(r'type="application/json">(.*?)</script>', a.decode()).group(1)
            self.assertEqual(json.loads(payload), data)
            run.write_report(data, target)
            self.assertEqual(a, target.read_bytes())
            with self.assertRaises(ValueError):
                run.write_report({"nan": float("nan")}, target)
            self.assertEqual(a, target.read_bytes())

    def test_modified_scope_is_rejected(self):
        args = SimpleNamespace(timem_src=None, fixture=None, documents=False, media=False, wechat=False, activity=None,
                               support=Path("."), archive=Path("."), term=[])
        with (patch.object(run.stats, "features", return_value=None),
              patch.object(run, "snapshot", side_effect=[1, 2]),
              patch.object(run, "read_streams", return_value={})):
            with self.assertRaises(PermissionError):
                run.analyze(args)

    def test_media_changed_before_export(self):
        args = SimpleNamespace(timem_src=None, fixture=None, documents=False, media=True,
                               pictures=Path("."), frame_cache=Path("frames.json"),
                               support=Path("."), archive=Path("."), wechat=False, activity=None, term=[])
        with (patch.object(run.stats, "features", return_value=None),
              patch.object(run.media, "read", side_effect=[("v1", {"photos": {"n": 1}}), ("v2", {})]),
              patch.object(run.frame_counts, "counts", return_value={"photos": {"n": 1}}),
              patch.object(run, "snapshot", return_value=None),
              patch.object(run, "read_streams", return_value={})):
            with self.assertRaises(run.SnapshotChanged):
                run.analyze(args)

    def test_frequency_dedup_and_breadth_have_different_units(self):
        rows = [(0, "a", "PINE pine", True), (5, "b", "ＰＩＮＥ   pine", True),
                (6, "b", "pine and ash", True), (86400, "b", "pine and ash", True),
                (2, "c", "pine belongs to someone else", False)]
        report = describe(rows, ["pine"], lambda seq, limit: None)
        word = report["words"]["pine"]
        self.assertEqual([word[k] for k in ("freq", "n", "unique", "rooms", "room_days")], [6,4,2,2,3])
        self.assertEqual(report["distinct_rows"], 2)
        self.assertEqual(report["rows"], 4)
        self.assertNotIn("pine and ash", str(report))

    def test_one_meeting_only_has_local_terms(self):
        rows = [(i, "room", "orchard orchard", True) for i in range(6)]
        single = describe(rows, [], None, meeting=True)
        self.assertFalse(single["words"])
        self.assertEqual(single["within"][0]["word"], "orchard")
        self.assertEqual(single["within"][0]["n"], 6)
        self.assertEqual(single["within"][0]["unique"], 1)
        self.assertEqual(single["within"][0]["freq"], 12)
        self.assertFalse(describe(rows, [], None)["within"])
        self.assertFalse(describe(rows[:5], [], None, meeting=True)["within"])
        self.assertFalse(describe(rows+[(7,"another","orchard",True)], [], None, meeting=True)["within"])
