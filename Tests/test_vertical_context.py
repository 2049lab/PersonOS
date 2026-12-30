"""Offline contract for the archive runtime, using only disposable fixtures."""
from __future__ import annotations

import shutil
import sqlite3
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_archive import archive, capture
from story_index import question_memories
import vertical_context as vertical


def message(number: int, text: str, reply_to: str = "") -> dict:
    author = "self" if number % 2 else "other"
    info = {"seq": str(number)}
    if reply_to:
        info["ref_id"] = reply_to
    return dict(id=f"example-{number}", at=f"2025-06-01T10:15:0{number}+08:00",
                role="user" if author == "self" else "participant", sender={"id": author},
                message_type="text", content=[dict(type="text", text=text), dict(type="json", data=info)])


def add_thread(k, *messages: dict, thread: str = "room") -> str:
    [result] = k.add(user_id=vertical.USER, items=[
        dict(schema_version="1.0", kind_version="1", kind="conversation", subtype="chat.im",
             source={"origin": "example"}, visibility="app", thread_id=thread, external_id=thread,
             occurred_at=messages[0]["at"], payload=dict(title="Example", messages=list(messages)))
    ])
    if result["status"] not in {"accepted", "updated"}:
        raise AssertionError(result)
    return result["item_id"]


class LocalRecall(unittest.TestCase):
    def test_timem_receives_all_sources_without_disabling_other_lenses(self):
        with vertical.open_context() as k:
            models = k.runtime.pipeline.models
            self.assertEqual(models.get("timem").sources, ("*/*",))
            self.assertFalse(models.get("timem").uses_lens)
            for name in ("life_timeline", "social_graph"):
                self.assertTrue(models.get(name).uses_lens)
            [result] = k.add(user_id=vertical.USER, subtype="doc", external_id="part", visibility="app",
                             occurred_at="2025-06-01T10:15:00+08:00", content="支持板型号为 P945。")
            self.assertEqual(result["status"], "accepted")
            self.assertTrue(k.flush(user_id=vertical.USER, timeout=30))
            package = k.context(vertical.USER, "P945", include_segments=True)
            sections = {s["memory_type"]: s["memories"] for s in package["sections"]}
            self.assertTrue(sections["timem"])
            self.assertFalse(sections["life_timeline"])
            self.assertFalse(sections["social_graph"])
            self.assertEqual(package["segments"][0]["sources"][0]["item_id"], result["item_id"])

    def test_question_search_stays_in_the_published_summaries(self):
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "atlas.sqlite3"
            db = sqlite3.connect(path)
            db.executescript("""
                CREATE TABLE state(stamp);
                INSERT INTO state VALUES('v1');
                CREATE TABLE stories(id, title, names, at, amount, kind, summary);
                INSERT INTO stories VALUES
                    ('a','Z17 Cedar Trail','手记',1700000000,1,'thread','周末去灯塔看日出'),
                    ('b','Z17 Cedar Lake','手记 · 聊天',1700000002,1,'goal','灯塔日出'),
                    ('c','Z17 Cedar','手记',1700000001,1,'person','灯塔日出'),
                    ('d','Cedar','手记',1700000003,1,'matter','无关');
                CREATE TABLE originals(body);
                INSERT INTO originals VALUES('hidden original');
            """)
            db.close()

            reader = vertical.SummaryReader()
            self.addCleanup(reader.close)

            def search(query, stamp="v1", **opts):
                request = dict(action="question", query=query, excluded=["聊天"], **opts)
                return question_memories(path, stamp, request, formal=True, related=reader.related)

            self.assertEqual([x["id"] for x in search("Cedar Z17")["items"]], ["a"])
            self.assertEqual([x["id"] for x in search("日出 灯塔")["items"]], ["a"])
            self.assertIsNone(search("Cedar Z17", "changed"))
            with patch.object(vertical, "open_context", side_effect=AssertionError("unexpected indexing")):
                self.assertEqual(search("Z17 Cedar")["items"][0]["id"], "a")
                self.assertEqual(search("hidden original")["items"], [])
                self.assertEqual(search("Cedar Z17", id="c")["items"], [])
                self.assertEqual(search("Lake Z17")["items"], [])

    def test_im_keeps_the_sender_message_and_thread(self):
        with vertical.open_context() as k:
            first = message(1, "amber")
            reply = message(2, "indigo", reply_to=first["id"])
            item_id = add_thread(k, first)
            self.assertEqual(add_thread(k, first, reply), item_id)
            self.assertNotEqual(add_thread(k, message(3, "text 3"), thread="sub"), item_id)
            [seg] = [hit for hit in vertical.evidence(k, "indigo")
                     if hit["sources"][0]["item_id"] == item_id]
            self.assertEqual(seg["subtype"], "chat.im")
            self.assertEqual([(m["role"], m["source"]["locator"]["message_id"]) for m in seg["entries"]],
                             [("user", "example-1"), ("participant", "example-2")])
            self.assertEqual(seg["entries"][1]["speaker"], "other")
            source = seg["sources"][0]
            original = k.item(vertical.USER, source["item_id"])["item"]
            self.assertEqual(source["item_version"], original["version"])
            self.assertEqual(original["payload"]["messages"][1]["content"][1]["data"]["ref_id"], "example-1")
            self.assertFalse(k.app("other").context(vertical.USER, "indigo", memory_types=["timem"],
                                                   include_segments=True).get("segments"))

    def test_native_story_and_official_timem_share_im_segments(self):
        from stories import STORY_TYPES, open_store
        with TemporaryDirectory() as tmp, open_store(Path(tmp)) as k:
            add_thread(k, message(2, "indigo"))
            self.assertTrue(k.flush(user_id=vertical.USER, memory_types=STORY_TYPES, timeout=30))
            [segment] = vertical.evidence(k, "indigo")
            self.assertEqual(segment["subtype"], "chat.im")
            for name in STORY_TYPES:
                pkg = k.context(vertical.USER, "indigo", memory_types=[name], include_segments=True)
                self.assertEqual([seg["segment_id"] for seg in pkg["segments"]], [segment["segment_id"]])
                entry = pkg["segments"][0]["entries"][0]
                self.assertEqual(entry["source"]["locator"]["message_id"], "example-2")
                self.assertEqual(entry["role"], "participant")

    def test_replacement_and_deletion_withdraw_the_clip(self):
        with vertical.open_context() as k:
            clip = capture("clip", kind="page", text="quartz", url="https://example.org", source="Browser")
            archive.operate(k, dict(op="put", channel="browser", capture=clip))
            [seg] = vertical.evidence(k, "quartz")
            self.assertEqual((seg["subtype"], seg["source_context"]["origin"]), ("doc", archive.BROWSER_ORIGIN))
            archive.operate(k, dict(op="put", channel="browser", capture=dict(clip, text="tourmaline")))
            self.assertEqual(vertical.evidence(k, "quartz"), [])
            self.assertEqual(len(vertical.evidence(k, "tourmaline")), 1)
            archive.operate(k, dict(op="remove", channel="browser", id="clip"))
            self.assertEqual(vertical.evidence(k, "tourmaline"), [])

    @unittest.skipUnless(shutil.which("ffmpeg"), "sample media generation requires ffmpeg")
    def test_standard_inputs_recall_the_right_original(self):
        with TemporaryDirectory() as tmp, vertical.open_context() as k:
            root = Path(tmp)
            for filename, source in [("sound.wav", "anullsrc=r=8000:cl=mono"),
                                     ("clip.mp4", "color=blue:s=128x128"), ("photo.png", "color=red:s=64x64")]:
                subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", source,
                                "-t", "0.3", *(["-frames:v", "1"] if filename.endswith(".png") else []),
                                str(root / filename)], check=True, timeout=20)
            (root / "demo.txt").write_text("sunflower")
            at = "2025-08-01T11:04:00+08:00"
            cases = [
                ("agent.session", "limestone", dict(messages=[dict(at=at, role="user", content="limestone")])),
                ("transcript.ambient", "firefly", dict(messages=[dict(at=at, role="participant", content="firefly")])),
                ("doc", "mercury", dict(content="mercury")),
                ("note", "lavender", dict(content="lavender")),
                ("audio", "crystal", dict(media=root / "sound.wav", transcript="crystal")),
                ("video", "woodpecker", dict(media=root / "clip.mp4", script=[dict(text="woodpecker", time_ms=[0, 300])])),
                ("image", "grassland", dict(media=root / "photo.png", description="grassland")),
                ("file", "sunflower", dict(path=str(root / "demo.txt"))),
            ]
            ids = {}
            for subtype, query, fields in cases:
                if subtype == "file":
                    raw = capture("file", kind="file", text="", source="Files")
                    [stored] = archive.operate(k, dict(op="put", channel="files", capture=raw, **fields))["rows"]
                    ids[subtype] = stored["itemID"]
                    continue
                [result] = k.add(user_id=vertical.USER, subtype=subtype, visibility="app", external_id=query,
                                 occurred_at=at, **fields)
                self.assertEqual(result["status"], "accepted", result)
                ids[subtype] = result["item_id"]
            for subtype, query, _ in cases:
                with self.subTest(subtype=subtype):
                    [seg] = vertical.evidence(k, query)
                    self.assertEqual(seg["subtype"], subtype)
                    self.assertEqual(seg["sources"][0]["item_id"], ids[subtype])


if __name__ == "__main__":
    unittest.main()
