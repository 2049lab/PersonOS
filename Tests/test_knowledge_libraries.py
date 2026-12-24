"""Real SDK round trips for local ordered card selections."""
import json
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import knowledge
import knowledge_libraries as books
import bridge
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_knowledge import fixture


class Libraries(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "store"
        self.source = Path(tmp.name) / "cards.jsonl"
        self.cards = [fixture(), dict(id="arc", title="Arc", content="Test arc."),
                      dict(id="clock", title="Clock", content="Independent.")]
        self.write(self.cards)
        knowledge.publish(self.root, self.source)

    def write(self, rows):
        self.source.write_text("".join(json.dumps(row) + "\n" for row in rows))

    def call(self, action="library_view", **kwargs):
        return books.request(self.root, dict(action=action, **kwargs))

    def create(self, name, ids):
        return self.call("save_library", name=name, cardIDs=ids, revision=self.call()["revision"])

    def test_shared_and_ordered(self):
        first = self.create("Geometry", ["arc", "distance"])
        second = self.create("Basics", ["distance"])
        self.assertEqual([c["id"] for c in json.loads(first["cardJSON"])], ["arc", "distance"])
        self.assertEqual(len(second["libraries"]), 2)
        self.assertNotIn("Test arc.", second["cardJSON"])
        self.assertNotIn("Length of a path.", (self.root / "libraries.json").read_text())
        with self.assertRaises(ValueError):
            self.call("delete_library", libraryID=first["libraryID"], revision=first["revision"])
        changed = self.call("save_library", name="New name", cardIDs=["arc"], libraryID=first["libraryID"],
                            revision=second["revision"])
        self.assertEqual(changed["count"], 1)
        deleted = self.call("delete_library", libraryID=first["libraryID"], revision=changed["revision"])
        self.assertEqual(deleted["count"], 3)
        self.assertEqual(self.call(libraryID=second["libraryID"])["count"], 1)

    def test_validations_and_missing(self):
        first = self.create("One", ["arc", "distance"])
        for name, ids in (("one", ["arc"]), (" ", ["arc"]), ("B", []),
                          ("B", ["arc", "arc"]), ("B", ["missing"])):
            with self.assertRaises(ValueError):
                self.create(name, ids)
        self.write([self.cards[0]])
        knowledge.publish(self.root, self.source)
        one = self.call(libraryID=first["libraryID"])
        self.assertEqual(one["count"], 1)
        self.assertNotIn("arc", one["cardJSON"])
        self.assertEqual(one["libraries"][0]["missing"], 1)
        with self.assertRaises(ValueError):
            self.call("export_library", libraryID=first["libraryID"], revision=first["revision"])
        self.write(self.cards)
        knowledge.publish(self.root, self.source)
        self.assertEqual(self.call(libraryID=first["libraryID"])["count"], 2)
        with self.assertRaises(ValueError):
            self.call(libraryID="no-such-library")

    def test_filtered_export(self):
        s = self.create("Basics", ["arc", "distance"])
        data = self.call("export_library", libraryID=s["libraryID"], revision=s["revision"])
        self.assertEqual(knowledge.read_source(data["exportJSONL"].encode()), [self.cards[1], self.cards[0]])
        self.assertNotIn("Independent.", data["exportJSONL"])

    def test_scope_before_ranking_and_stale_library(self):
        rows = [dict(id=f"other{i}", title="路线图", content="Elsewhere") for i in range(9)]
        rows.append(dict(id="wanted", title="绘制产品路线图", content="Here"))
        self.write(rows)
        knowledge.publish(self.root, self.source)
        book = self.create("Only", ["wanted"])
        query = dict(action="knowledge_context", query="路线图", libraryID=book["libraryID"], name="Only")
        hits = bridge.request(self.root, query)["hits"]
        self.assertEqual([r["id"] for r in hits], ["wanted"])
        self.assertEqual(bridge.request(self.root, dict(query, query="Elsewhere"))["hits"], [])
        self.write(rows[:-1])
        knowledge.publish(self.root, self.source)
        self.assertEqual(bridge.request(self.root, query)["hits"], [])
        self.assertEqual(bridge.request(self.root, dict(action="library_choices"))["choices"],
                         [dict(id=book["libraryID"], name="Only")])
        self.call("delete_library", libraryID=book["libraryID"], revision=self.call()["revision"])
        with self.assertRaisesRegex(ValueError, "知识库"):
            knowledge.lookup(self.root, "路线图", library_id=book["libraryID"], library_name="Only")

    def test_question_rejects_stale_or_incomplete_selection(self):
        original = self.create("Basics", ["arc"])
        selected = dict(libraryID=original["libraryID"], name="Basics")
        query = dict(action="knowledge_context", query="Clock")
        self.assertEqual(bridge.request(self.root, {**query, **selected})["hits"], [])
        self.call("save_library", libraryID=original["libraryID"], name="Time", cardIDs=["clock"],
                  revision=original["revision"])
        replacement = self.create("Basics", ["distance"])
        for scope in (selected, dict(libraryID=original["libraryID"]), dict(name="Basics")):
            with self.subTest(scope=scope), self.assertRaisesRegex(bridge.ReadError, "重新选择"):
                bridge.request(self.root, {**query, **scope})
        self.assertEqual(bridge.request(self.root, dict(query, libraryID=replacement["libraryID"],
                                                       name="Basics"))["hits"], [])
        current = dict(query, libraryID=original["libraryID"], name="Time")
        for request in (current, query):
            self.assertEqual([hit["id"] for hit in bridge.request(self.root, request)["hits"]], ["clock"])

    def test_reading_topics_do_not_change_exports(self):
        book = self.create("Study", ["arc", "clock"])
        books.save_topics(self.root, self.cards[1:], {
            "arc": ("Geometry", ["clock", "arc"]), "clock": ("Physics", ["arc"])})
        selected = self.call(libraryID=book["libraryID"])
        self.assertEqual(json.loads(selected["cardJSON"])[0]["view"],
                         dict(reviewGroup="Geometry", related=["clock"]))
        self.assertEqual(selected["catalog"][1]["topic"], "Geometry")
        data = self.call("export_library", libraryID=book["libraryID"], revision=selected["revision"])
        self.assertEqual(knowledge.read_source(data["exportJSONL"].encode()), self.cards[1:])
        self.write([dict(self.cards[1], title="A different subject")])
        knowledge.publish(self.root, self.source)
        self.assertNotIn("view", json.loads(self.call()["cardJSON"])[0])

    def test_two_editors_cannot_overwrite_each_other(self):
        view = self.create("Original", ["clock"])

        def change(name):
            try:
                self.call("save_library", name=name, cardIDs=["clock"], libraryID=view["libraryID"],
                          revision=view["revision"])
                return True
            except ValueError:
                return False

        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sum(pool.map(change, ["A", "B"])), 1)
        self.assertIn(self.call()["libraries"][0]["name"], ("A", "B"))

    def test_source_changed_after_preview(self):
        self.write([dict(self.cards[1], content="Reviewed version.")])
        token = knowledge.plan_import(self.root, self.source)["token"]
        self.write([dict(self.cards[1], content="Other version.")])
        with self.assertRaises(ValueError):
            knowledge.merge_import(self.root, self.source, token)
        self.assertEqual(knowledge.list_cards(self.root)[1], self.cards[1])

    def test_broken_catalog_is_not_replaced(self):
        path = self.root / "libraries.json"
        path.write_text('{"version": 2, "libraries": []}')
        with self.assertRaises(ValueError):
            self.call("save_library", name="X", cardIDs=["clock"], revision="stale")
        self.assertEqual(json.loads(path.read_bytes())["version"], 2)
        self.assertEqual(len(knowledge.list_cards(self.root)), 3)

    def test_add_update_and_reopen(self):
        old = self.create("Basics", ["arc", "distance"])
        first = {c["id"]: c["collectedAt"] for c in old["catalog"]}
        self.create("Second", ["arc"])
        times = knowledge.phone_page(self.root, "", 0, 10)
        self.write([dict(self.cards[1], content="Revised."), dict(id="sphere", title="Sphere", content="Round.")])
        os.utime(self.source, (100, 100))
        preview = knowledge.plan_import(self.root, self.source)
        self.assertEqual(preview["added"], 1)
        self.assertEqual(preview["updates"], ["Arc"])
        with self.assertRaises(ValueError):
            knowledge.merge_import(self.root, self.source, "expired")
        start = time.time()
        knowledge.merge_import(self.root, self.source, preview["token"])
        current = {c["id"]: c["collectedAt"] for c in self.call()["catalog"]}
        self.assertGreaterEqual(current.pop("sphere"), start)
        self.assertEqual(current, first)
        self.assertEqual(len(knowledge.list_cards(self.root)), 4)
        for lib in self.call()["libraries"]:
            data = self.call(libraryID=lib["id"])
            self.assertIn("Revised.", data["cardJSON"])
            self.assertNotIn("Sphere", data["cardJSON"])
        self.assertEqual(self.call(libraryID=old["libraryID"])["count"], 2)
        self.assertEqual(knowledge.phone_page(self.root, "", 0, 10)[0], times[0])
        self.assertFalse(knowledge.plan_import(self.root, self.source)["updates"])
        with self.assertRaises(ValueError):
            knowledge.merge_import(self.root, self.source, preview["token"])

    def test_undated_cards_stay_undated_after_import(self):
        manifest = json.loads((self.root / "knowledge.json").read_bytes())
        (self.root / manifest["folder"] / "collected-at.json").unlink()
        self.assertTrue(all(c.get("collectedAt") is None for c in self.call()["catalog"]))
        self.write([dict(self.cards[1], content="Updated."), dict(id="new", title="New", content="Added.")])
        knowledge.merge_import(self.root, self.source, knowledge.plan_import(self.root, self.source)["token"])
        selected = self.create("Mixed", ["arc", "new"])
        dates = {c["id"]: c.get("collectedAt") for c in selected["catalog"]}
        self.assertIsNotNone(dates.pop("new"))
        self.assertTrue(all(value is None for value in dates.values()))
        self.assertNotIn("collectedAt", selected["cardJSON"])
        exported = self.call("export_library", revision=selected["revision"], libraryID=selected["libraryID"])
        self.assertNotIn("collectedAt", exported["exportJSONL"])

    def test_no_title_guess_and_no_unrelated_removal(self):
        self.write([dict(title="Ambiguous", content="First.")])
        token = knowledge.plan_import(self.root, self.source)["token"]
        knowledge.merge_import(self.root, self.source, token)
        self.write([dict(title="Ambiguous", content="Second.")])
        with self.assertRaises(ValueError):
            knowledge.plan_import(self.root, self.source)
        self.assertEqual(len(knowledge.list_cards(self.root)), 4)


if __name__ == "__main__":
    unittest.main()
