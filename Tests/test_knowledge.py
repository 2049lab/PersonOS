"""Exercise the real Kristal registration, permissions and provenance offline."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import knowledge


def fixture(name="distance", title="Distance"):
    return dict(schemaVersion=2, id=name, title=title, definition="Length of a path.",
                takeaway="Length is nonnegative.", principle="Add the distances.",
                example="Two unit segments give two.", limitations="Use the same unit.",
                aliases=["path length"], sources=[{"label": "Example"}])


class Cards(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "cards.jsonl"
        self.home = Path(tmp.name) / "store"

    def write(self, rows):
        self.path.write_text("".join(json.dumps(row) + "\n" for row in rows))
        return knowledge.publish(self.home, self.path)

    def test_minimal_markdown(self):
        one = dict(title="Motion", content="Movement.\n\n## Speed\n\n**Ratio** $d/t$.")
        two = dict(id="arc", title="Arc", aliases=["curve"], content="Part of a circle.")
        pointer = self.write([one,two])
        rows = knowledge.list_cards(self.home)
        self.assertEqual(rows[0]["content"], one["content"])
        self.assertEqual(rows[1], two)
        self.assertEqual(len(rows[0]["id"]), 32)
        with knowledge.open_store(self.home / pointer["folder"], 2) as k:
            hit, = k.context("local", query="curve", memory_types=["knowledge"])["sections"][0]["memories"]
            self.assertEqual(hit["data"], dict(id="arc", title="Arc", aliases=["curve"]))
            self.assertEqual(hit["content"], two["content"])
        for row in (dict(one, content=" "), dict(one, greeks=[]), dict(one, aliases=[3])):
            with self.assertRaises(ValueError):
                self.write([row])
        self.assertEqual(knowledge.list_cards(self.home),rows)

    def test_legacy_sections(self):
        row = dict(fixture(), parts=[dict(name="Component", role="A useful role.")],
                   greeks=[["Sensitivity", "The original explanation."]],
                   execution="Handle the edge case.", chartLessons=[])
        self.write([row])
        card, = knowledge.list_cards(self.home)
        self.assertEqual(set(card), {"id","title","aliases","content"})
        for value in ("A useful role.", "The original explanation.", "Handle the edge case."):
            self.assertIn(value, card["content"])

    def test_upgrade_original_and_rollback(self):
        source = fixture()
        before = self.write([source])
        manifest = self.home / "knowledge.json"
        before.pop("format")
        manifest.write_text(json.dumps(before))
        after = self.write([source])
        self.assertNotEqual(after["folder"], before["folder"])
        backup = self.home / ("previous-" + before["folder"] + ".json")
        self.assertEqual(json.loads(backup.read_bytes()), before)
        self.assertTrue((self.home / before["folder"] / "kristal.db").exists())
        self.assertEqual(after, self.write([source]))

    def test_specific_recall(self):
        row = dict(fixture(), implementations=[dict(name="ManhattanDistance", method="Add absolute differences.",
                                                     sources=[dict(title="Geometry")])],
                   variants=[dict(title="Arc length", definition="Distance on the curve.")])
        self.write([row])
        for term, detail in (("如何计算 ManhattanDistance？", "Add absolute differences."),
                             ("Explain arc length", "Distance on the curve.")):
            hit, = knowledge.lookup(self.home, term)
            self.assertIn(detail, hit["text"])
            self.assertEqual(hit["id"], row["id"])
        self.assertFalse(knowledge.lookup(self.home, "OtherManhattanDistance"))
        self.assertNotIn("absolute differences", knowledge.lookup(self.home, "Distance")[0]["text"])

    def test_same_name_does_not_override_definition(self):
        row = dict(fixture(), implementations=[dict(name="Distance", method="Custom rounding.")])
        self.write([row])
        self.assertNotIn("Custom rounding", knowledge.lookup(self.home, "Distance")[0]["text"])
        self.assertIn("Custom rounding", knowledge.lookup(self.home, "Distance 源码")[0]["text"])

    def test_reject_broken_extensions(self):
        for extra in [dict(variants=[dict(title="Arc", math=[["arc", "r t"]])]),
                      dict(implementations=[{}]), dict(sources=[{}]), dict(aliases=[None])]:
            with self.subTest(keys=list(extra)), self.assertRaises(ValueError):
                knowledge.read_source(json.dumps(dict(fixture(), **extra)).encode())

    def test_phone_page(self):
        self.assertEqual(knowledge.phone_page(self.home, "", 0, 5), [])
        first = fixture()
        second = dict(id="step", title="Step", content="A distance of one metre.", aliases=["footstep"])
        self.write([first, second])
        page = knowledge.phone_page(self.home, "DISTANCE", 1, 1)
        self.assertEqual([r["id"] for r in page], ["step"])
        self.assertEqual(set(page[0]), {"id", "title", "content", "created"})
        self.assertAlmostEqual(page[0]["created"], self.path.stat().st_mtime, places=2)
        self.assertEqual(knowledge.phone_page(self.home, "footstep", 0, 5), page)
        self.assertEqual(knowledge.phone_page(self.home, "metre", 0, 5), page)
        self.assertEqual(knowledge.phone_page(self.home, "DISTANCE", 2, 1), [])
        self.write([first])
        self.assertEqual(knowledge.phone_page(self.home, "footstep", 0, 5), [])

    def test_lifecycle(self):
        a = fixture()
        b = dict(fixture("speed", "Speed"), aliases=["velocity"], notation="d is length, t is time.",
                 math=[["speed", r"\frac{d}{t}"]], reading="Double t to halve speed at fixed d.")
        rows = [a, b]
        pointer = self.write(rows)
        self.assertEqual(pointer, self.write(rows))
        self.assertEqual(knowledge.list_cards(self.home), [knowledge.as_card(row) for row in rows])
        with knowledge.open_store(self.home / pointer["folder"], 2) as k:
            self.assertIn("knowledge", [m["memory_type"] for m in k.memory_types()["memory_types"]])
            got = k.context("local", query="velocity", memory_types=["knowledge"], include_segments=True)
            hits = got["sections"][0]["memories"]
            self.assertEqual(len(hits), 1)
            self.assertEqual(hits[0]["data"], dict(id="speed", title="Speed", aliases=["velocity"]))
            self.assertEqual(hits[0]["content"], knowledge.as_card(b)["content"])
            self.assertIn(b["math"][0][1], hits[0]["content"])
            self.assertEqual(hits[0]["sources"][0]["segment_id"], got["segments"][0]["segment_id"])
            self.assertEqual(len(hits[0]["sources"][0]["items"]), 1)
            segment, = k.get_segments("local", [hits[0]["sources"][0]["segment_id"]])["segments"]
            source, = segment["sources"]
            self.assertEqual(source["item_id"], hits[0]["sources"][0]["items"][0]["item_id"])
            doc = k.item("local", source["item_id"])["item"]
            self.assertEqual(doc["external_id"], "knowledge-speed")
            self.assertEqual(doc["payload"]["content"][1]["data"]["card"], b)
            self.assertIn(b["math"][0][1], doc["payload"]["content"][0]["text"])
            self.assertEqual(segment["data"], hits[0]["data"])
            self.assertEqual(segment["text"], hits[0]["content"])
            self.assertFalse(k.context("other", query="velocity", memory_types=["knowledge"])["sections"][0]["memories"])
            self.assertFalse(k.context("local", query="unknown", memory_types=["knowledge"])["sections"][0]["memories"])
            self.assertFalse(k.app("other").context("local", query="velocity", memory_types=["knowledge"])["sections"][0]["memories"])
        self.assertEqual(knowledge.lookup(self.home, "velocity")[0]["title"], "Speed")
        for invalid in ([], [a,a], [dict(b, math=[["a"]])], [dict(b, notation="")]):
            with self.assertRaises(ValueError):
                self.write(invalid)
            self.assertEqual(knowledge.list_cards(self.home), [knowledge.as_card(row) for row in rows])
        self.write([dict(a, title="Distance revised")])
        self.assertEqual([row["title"] for row in knowledge.list_cards(self.home)], ["Distance revised"])
        self.assertEqual(knowledge.lookup(self.home, "velocity"), [])


if __name__ == "__main__":
    unittest.main()
