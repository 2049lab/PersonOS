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
from test_hi import hi, row
from test_archive import archive, capture
from story_index import question_memories, related_page
from stories import StoryReader
import story_atlas
import vertical_context as vertical


class LocalRecall(unittest.TestCase):
    def test_timem_receives_all_sources_without_disabling_other_lenses(self):
        with vertical.open_context() as k:
            models = k.runtime.pipeline.models
            self.assertEqual(models.get("timem").sources, ("*/*",))
            self.assertFalse(models.get("timem").uses_lens)
            for name in ("life_timeline", "social_graph"):
                self.assertTrue(models.get(name).uses_lens)
            [result] = k.add(user_id=hi.USER, subtype="doc", external_id="part", visibility="app",
                             occurred_at="2025-06-01T10:15:00+08:00", content="支持板型号为 P945。")
            self.assertEqual(result["status"], "accepted")
            self.assertTrue(k.flush(user_id=hi.USER, timeout=30))
            package = k.context(hi.USER, "P945", include_segments=True)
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
                    ('b','Z17 Cedar Lake','手记 · Hi',1700000002,1,'goal','灯塔日出'),
                    ('c','Z17 Cedar','手记',1700000001,1,'person','灯塔日出'),
                    ('d','Cedar','手记',1700000003,1,'matter','无关');
                CREATE TABLE originals(body);
                INSERT INTO originals VALUES('hidden original');
            """)
            db.close()
            reader = vertical.SummaryReader()
            self.addCleanup(reader.close)

            def search(query, stamp="v1", **opts):
                request = dict(action="question", query=query, excluded=["Hi"], **opts)
                return question_memories(path, stamp, request, formal=True, related=reader.related)

            self.assertEqual([x["id"] for x in search("Cedar Z17")["items"]], ["a"])
            self.assertEqual([x["id"] for x in search("日出 灯塔")["items"]], ["a"])
            self.assertIsNone(search("Cedar Z17", "changed"))
            with patch.object(vertical, "open_context", side_effect=AssertionError("unexpected indexing")):
                self.assertEqual(search("Z17 Cedar")["items"][0]["id"], "a")
                self.assertEqual(search("hidden original")["items"], [])
                self.assertEqual(search("Cedar Z17", id="c")["items"], [])
                self.assertEqual(search("Lake Z17")["items"], [])

    def test_scoped_context_reuses_the_ledger_and_encoder_only_on_the_host(self):
        from kristal import Kristal
        from kristal.domain.memory.external import ExternalMemoryModel

        class Encoder:
            installed, model_id, dim = True, "mock", 2

            def __init__(self):
                self.writes = []

            def embed(self, texts, *, query, instruct):
                if not query:
                    self.writes.extend(texts)
                return [[1., 0.] if "pier" in t or "ferry" in t else [0., 1.] for t in texts]

        encoder = Encoder()
        with TemporaryDirectory() as tmp:
            path = Path(tmp)
            worker = StoryReader(path, encoder)
            self.addCleanup(worker.close)
            rows = [dict(id="a", title="pier", summary="reservation", at=1700000000),
                    dict(id="b", title="bus", summary="ticket", at=1700000001)]

            def ids():
                result = worker.call(dict(action="manual", manual=rows, query="ferry"), path, path)
                self.assertNotIn("reservation", str(result))
                return [r["id"] for r in result["items"]]

            with (patch.object(Kristal, "context", autospec=True, side_effect=Kristal.context) as context,
                  patch.object(ExternalMemoryModel, "recall", autospec=True,
                               side_effect=ExternalMemoryModel.recall) as recall):
                self.assertEqual(ids(), ["a"])
                self.assertEqual(ids(), ["a"])
                self.assertEqual((context.call_count, recall.call_count, len(encoder.writes)), (2, 2, 2))
                self.assertNotIn("ferry", str(context.call_args))
                rows[0]["title"] = "garage"
                self.assertEqual(ids(), [])
                self.assertEqual(len(encoder.writes), 3)
                rows.clear()
                self.assertEqual(ids(), [])
            with self.assertRaises(ValueError):
                worker.call(dict(action="sync", query="anything"), path, path)

    def test_published_facets_and_connectors_use_only_their_own_projection(self):
        reader = vertical.SummaryReader()
        self.addCleanup(reader.close)
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "atlas.sqlite3"
            db = sqlite3.connect(path)
            db.executescript("""
                CREATE TABLE state(stamp, stats);
                INSERT INTO state VALUES('v1','{}');
                CREATE TABLE stories(id, title, names, at, amount, kind, summary, mixed);
                INSERT INTO stories VALUES
                    ('x','blue trail','Hi',1700000000,1,'goal','sunrise',0),
                    ('y','blue trail','Hi',1700000000,1,'person','sunrise',0),
                    ('z','sunrise blue','Hi',1700000000,1,'goal','literal',0);
                CREATE TABLE steps(story,head,body);
                CREATE TABLE originals(id,name,at,title,body,original);
                INSERT INTO originals VALUES
                    ('a','Hi',1700000000,'blue trail','sunrise',null),
                    ('b','手记',1700000000,'blue trail','sunrise',null);
            """)
            db.close()

            def search(action, mode, offset=0):
                req = dict(action=action, mode=mode, query="sunrise blue", offset=offset)
                result = related_page(lambda r: story_atlas.read(path, "v1", r), req, reader.related)
                return [row["id"] for row in result["items"]]

            self.assertEqual(search("facet", 3), ["z", "x"])
            self.assertEqual(search("facet", 3, offset=1), ["x"])
            self.assertEqual(search("facet", 4), ["y"])
            self.assertEqual(search("library", 2), ["a"])

    def test_worker_discards_a_result_if_publication_changes_before_delivery(self):
        from original_search import DesktopSearch
        from story_sources import digest

        with TemporaryDirectory() as tmp:
            path = Path(tmp)
            worker = DesktopSearch(path)
            self.addCleanup(worker.close)
            args = dict(story=dict(action="facet", mode=4, query="sunrise blue"),
                        archive=str(path / "archive"), media=str(path / "media"))
            stamp = digest("before" + "edition")
            row = dict(id="a", title="blue", at=1700000000, summary="sunrise", names="Hi", amount=1)

            def published(_, generation, request, *, limit=50):
                self.assertEqual(generation, stamp)
                self.assertEqual(request["mode"], 4)
                return dict(status="ready", stamp=stamp, items=[] if request["query"] else [row])

            with (patch("story_atlas.revision", return_value="edition"),
                  patch("story_atlas.read", side_effect=published),
                  patch("stories.signature", side_effect=["before", "before", "before", "after"])):
                self.assertEqual(worker.call(args)["items"], [row])
                self.assertEqual(worker.call(args), dict(status="changed"))

    def test_uninstalled_encoder_prunes_withdrawals_and_never_embeds_queries(self):
        from kristal.starter.passages import PassageMemory

        class Encoder:
            installed, model_id, dim = True, "local", 2

            def embed(self, texts, *, query, instruct):
                if not self.installed:
                    raise AssertionError("Encoder is unavailable")
                return [[1., 0.] for _ in texts]

        encoder = Encoder()
        reader = vertical.SummaryReader(encoder)
        self.addCleanup(reader.close)
        rows = [dict(id="a", title="pier", summary="boat", at=1700000000),
                dict(id="b", title="library", summary="books", at=1700000001)]
        with (patch.object(PassageMemory, "connect", autospec=True, side_effect=PassageMemory.connect) as connect,
              patch.object(PassageMemory, "prune", autospec=True, side_effect=PassageMemory.prune) as prune,
              patch.object(PassageMemory, "context", autospec=True, side_effect=PassageMemory.context) as context):
            self.assertEqual(len(reader.related("harbour", rows)), 2)
            directory = connect.call_args.args[1] / "index"

            def count():
                db = sqlite3.connect((directory / "kristal.db").as_uri() + "?mode=ro", uri=True)
                try:
                    return db.execute("SELECT count(*) FROM kristal_vectors").fetchone()[0]
                finally:
                    db.close()

            self.assertEqual(count(), 2)
            encoder.installed = False
            self.assertEqual(reader.related("books", rows[1:]), rows[1:])
            self.assertFalse(context.call_args.kwargs["vectors"])
            self.assertEqual(count(), 1)
            self.assertFalse(reader.related("boat", []))
            self.assertEqual(prune.call_count, 2)
            self.assertEqual(count(), 0)
            self.assertFalse(prune.call_args.args[0].ready)

    def test_published_scope_includes_older_evidence_without_rewriting_the_ledger(self):
        from kristal import Kristal
        from story_sources import digest

        with TemporaryDirectory() as tmp:
            support = Path(tmp)
            folder = support / "TiMem/engine"
            folder.mkdir(parents=True)
            db = sqlite3.connect(folder / "atlas.sqlite3")
            db.executescript("""
                CREATE TABLE state(stamp, stats);
                CREATE TABLE stories(id, title, names, at, amount, kind, summary, mixed);
                CREATE TABLE steps(story,head,body);
            """)
            db.execute("INSERT INTO state VALUES(?, '{}')", (digest("beforeedition"),))
            db.executemany("INSERT INTO stories VALUES(?, 'city', 'Hi', ?, 1, 'goal', ?, 0)",
                           [(str(i), 1700000000 + i, "trail sunrise" if not i else "bus") for i in range(850)])
            db.commit()
            db.close()
            worker = StoryReader(support, None)
            self.addCleanup(worker.close)
            request = dict(action="facet", mode=3, query="sunrise trail")
            with (patch("story_atlas.revision", return_value="edition"),
                  patch("stories.signature", return_value="before"),
                  patch.object(Kristal, "add", autospec=True, side_effect=Kristal.add) as writes):
                for _ in range(2):
                    result = worker.call(request, support, support)
                    self.assertEqual([x["id"] for x in result["items"]], ["0"])
                self.assertEqual(writes.call_count, 1)

    def test_im_keeps_the_sender_message_and_thread(self):
        with vertical.open_context() as k:
            chat = dict(chat="room", topic="", kind="2", name="Example")
            first = row(1, data={"plainText": {"text": "amber"}})
            reply = dict(row(2, data={"plainText": {"text": "indigo"}}), refId=first["id"])
            hi.save(k, "demo", chat, [first])
            hi.save(k, "demo", chat, [first, reply])
            hi.save(k, "demo", dict(chat, topic="sub"), [row(3)])
            [seg] = vertical.evidence(k, "indigo")
            self.assertEqual(seg["subtype"], "chat.im")
            self.assertEqual([(m["role"], m["source"]["locator"]["message_id"]) for m in seg["entries"]],
                             [("user", "example-1"), ("participant", "example-2")])
            self.assertEqual(seg["entries"][1]["speaker"], hi.digest("other")[:32])
            source = seg["sources"][0]
            original = k.item(hi.USER, source["item_id"])["item"]
            self.assertEqual(source["item_version"], original["version"])
            self.assertEqual(original["payload"]["messages"][1]["content"][1]["data"]["ref_id"], "example-1")
            self.assertFalse(k.app("other").context(hi.USER, "indigo", memory_types=["timem"],
                                                   include_segments=True).get("segments"))

    def test_native_story_and_official_timem_share_im_segments(self):
        from stories import STORY_TYPES, open_store
        with TemporaryDirectory() as tmp, open_store(Path(tmp)) as k:
            chat = dict(chat="room", topic="", kind="2", name="Example")
            hi.save(k, "demo", chat, [row(2, data={"plainText": {"text": "indigo"}})])
            self.assertTrue(k.flush(user_id=hi.USER, memory_types=STORY_TYPES, timeout=30))
            [segment] = vertical.evidence(k, "indigo")
            self.assertEqual(segment["subtype"], "chat.im")
            for name in STORY_TYPES:
                pkg = k.context(hi.USER, "indigo", memory_types=[name], include_segments=True)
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
                [result] = k.add(user_id=hi.USER, subtype=subtype, visibility="app", external_id=query,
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
