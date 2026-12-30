"""Exercise the shipped Kristal + TiMem chain against synthetic, versioned readings."""
import json
import os
import sqlite3
from contextlib import closing, contextmanager
import tempfile
from types import SimpleNamespace
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from pathlib import Path
from unittest.mock import patch

from kristal import Kristal
from kristal.domain.memory.external import ExternalMemoryModel
from timem import Memory
from timem.passages import PassageIndex

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Mac/Kristal"), str(ROOT / "Scripts/session_memory")]
import original_search as search
import search_index


def reading():
    return dict(key="session-a", id="reading-a", item="item-a", item_version=7, title="行程调整",
                summary="前往码头的安排有变化", summary_refs=["U1"], signals=[], claims=[],
                evidence={"U1": "通行证代号 W78T，傍晚从西门进。"},
                citations={"U1": dict(at="2026-01-01T12:30:00+08:00", role="user", id="turn-1")})


class Embeddings:
    dim = 3
    model_id = "test-model"
    installed = True

    def __init__(self):
        self.documents = []
        self.queries = []

    def embed(self, texts, *, query=False, instruct=""):
        if query:
            self.queries.extend(texts)
        else:
            self.documents.extend(texts)
        return [[1., 0., 0.] if "码头" in t or "船" in t else
                [0., 0., 1.] if "西门" in t or "日落方向" in t else [0., 1., 0.] for t in texts]

    def close(self):
        pass


def snapshot(stamp="a", row=None):
    items = {} if row is None else {row["item"]: stamp}
    raw = dict(stamp=stamp, original_stamp=stamp, items=items, raw_items=items if row is None else {},
               documents=lambda ids, **kw: [])
    if row is None:
        return SimpleNamespace(**raw, readings={}, metadata={})
    return SimpleNamespace(**raw, readings={row["item"]: row},
                           metadata={row["item"]: {"version": row["item_version"]}})


def live_stamp(current):
    def stamp(*_, readings=True):
        view = current()
        return view.stamp if readings else view.original_stamp
    return patch.object(search.search_sources, "stamp", side_effect=stamp)


class SearchTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.support = Path(folder.name)
        self.encoder = Embeddings()
        self.request = dict(archive="/unused", readings=True, term="W78T", excluded=[],
                            allowed={"item-a": 7}, limit=3)

    @contextmanager
    def recall_route(self, term):
        """Trace a real SDK read all the way into TiMem, including text-only requests."""
        calls = []
        segments = set()
        route = [Kristal.context, ExternalMemoryModel.recall, PassageIndex.recall]

        def trace(method):
            def run(*args, **kwargs):
                calls.append(method.__qualname__)
                result = method(*args, **kwargs)
                if method is route[0]:
                    segments.update(s["segment_id"] for s in result["segments"])
                calls.append("/" + method.__qualname__)
                return result
            return run

        with (
            patch.object(Kristal, "context", trace(route[0])),
            patch.object(ExternalMemoryModel, "recall", trace(route[1])),
            patch.object(PassageIndex, "recall", autospec=True, side_effect=trace(route[2])) as passages,
        ):
            yield segments
        names = [method.__qualname__ for method in route]
        self.assertEqual(calls, names + ["/" + name for name in reversed(names)])
        self.assertEqual(passages.call_args.kwargs["allowed"], {"item-a": "a"})
        self.assertEqual(passages.call_args.kwargs["versions"]["item-a"], 7)
        self.assertEqual(passages.call_args.args[1], term)

    def test_authority_change_during_search_requires_fresh_vectors(self):
        view = snapshot("first", reading())
        with (
            closing(search.DesktopSearch(self.support, self.encoder)) as worker,
            patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
            live_stamp(lambda: view),
        ):
            context = worker.shared.memory.context

            def withdraw_after_recall(*args, **kwargs):
                nonlocal view
                hits = context(*args, **kwargs)
                if view.stamp == "first":
                    self.assertEqual([h.item for h in hits], ["item-a"])
                    view = snapshot("second")
                return hits

            with patch.object(worker.shared.memory, "context", side_effect=withdraw_after_recall):
                self.assertFalse(worker.call(dict(self.request, term="乘船"))["hits"])
            self.assertEqual(view.stamp, "second")
            worker.maintain(view, wait=True)
            self.assertFalse(worker.shared.memory.items)

    def test_without_encoder_text_still_uses_external_recall_and_visibility(self):
        view = snapshot("a", reading())
        view.readings["item-b"] = dict(reading(), id="reading-b", item="item-b")
        view.items["item-b"] = "b"
        view.metadata["item-b"] = {"version": 7}
        self.encoder.installed = False
        with (
            closing(search.DesktopSearch(self.support, self.encoder)) as worker,
            patch.object(search.search_sources, "snapshot", return_value=view),
            patch.object(search.search_sources, "stamp", return_value="a"),
            patch.object(self.encoder, "embed", side_effect=AssertionError),
        ):
            with self.recall_route("码头") as segments:
                hit, = worker.call(dict(self.request, term="码头"))["hits"]
            self.assertIn(hit["segment"], segments)
            self.assertEqual((hit["item"], hit["kind"]), ("item-a", "摘要"))
            self.assertEqual([c["id"] for c in hit["citations"]], ["turn-1"])
            self.assertFalse(worker.call(dict(self.request, term="乘船"))["hits"])

    def test_context_sources_and_real_vector_route(self):
        with patch.object(search.search_sources, "snapshot", return_value=snapshot("a", reading())), \
             patch.object(search.search_sources, "stamp", return_value="a"):
            with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
                with self.recall_route("W78T") as segments:
                    hit, = worker.call(self.request)["hits"]
                self.assertIn(hit["segment"], segments)
                self.assertEqual((hit["item"], hit["kind"]), ("item-a", "引文"))
                self.assertEqual(hit["citations"][0]["id"], "turn-1")
                self.assertIn("W78T", hit["excerpt"])
                self.assertFalse(self.encoder.queries)
                self.assertEqual(self.encoder.documents, ["行程调整\n前往码头的安排有变化", reading()["evidence"]["U1"]])
            with closing(search.DesktopSearch(self.support, self.encoder)) as reopened:
                request = dict(self.request, term="乘船")
                reopened.shared.acquire()
                with self.recall_route("乘船") as segments:
                    hit, = reopened.call(request)["hits"]
                self.assertIn(hit["segment"], segments)
                self.assertEqual(self.encoder.queries, ["乘船"])
                self.assertEqual((hit["item"], hit["version"], hit["kind"]), ("item-a", 7, "摘要"))
                self.assertEqual(self.encoder.documents, ["行程调整\n前往码头的安排有变化", reading()["evidence"]["U1"]])
                for subset in (dict(excluded=["item-a"]), dict(allowed={"item-a": 6}),
                               dict(allowed={}), dict(readings=False)):
                    self.assertFalse(reopened.call(dict(request, **subset))["hits"])
                    self.assertFalse(reopened.call(dict(self.request, **subset))["hits"])

    def test_vector_and_text_reuse_one_read_of_the_authorized_originals(self):
        view = snapshot()
        view.items = view.raw_items = {"item-a": "a", "item-b": "b"}
        view.metadata = {key: {"version": 7} for key in view.items}
        loads = []

        def documents(ids, *, include_readings):
            self.assertFalse(include_readings)
            loads.append(set(ids))
            for item in loads[-1]:
                yield dict(item=item, version=7, title="", note="", chunks=[{"text": "码头 " + item}])

        view.documents = documents
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            worker.shared.acquire()
            worker.shared.sync(view)
            self.assertEqual(loads, [set(view.items)])
            with self.recall_route("乘船") as segments:
                hit, = worker.find(view, "乘船", {"item-a"}, 3)
            self.assertIn(hit["segment"], segments)
            self.assertEqual((hit["item"], hit["excerpt"]), ("item-a", "码头 item-a"))
            self.assertTrue(hit["raw"])
            self.assertFalse(worker.find(view, "item-b", {"item-a"}, 3))
            self.assertEqual(loads, [set(view.items)])

    def test_no_encoder_uncited_turn_survives_l2_refresh_without_reloading_original(self):
        view = snapshot("first", reading())
        view.raw_items = {"item-a": "raw-v1"}
        self.encoder.installed = False
        body = "雨" * 467 + "剪票时出示 Q98Y 车票" + "晴" * 240
        message = dict(message="turn-000000003", at="2026-02-01T01:02:03+00:00", role="user",
                       offset=768, text=body)
        loads = []

        def documents(ids, *, include_readings):
            self.assertFalse(include_readings)
            loads.append(list(ids))
            yield dict(item="item-a", version=7, title="行程", note="", chunks=[message])

        view.documents = documents
        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
              live_stamp(lambda: view)):
            request = dict(self.request, term="Q98Y")
            raw, = worker.call(request)["hits"]
            self.assertTrue(raw["raw"])
            self.assertIn("Q98Y", raw["excerpt"])
            self.assertIn(raw["excerpt"], body)
            self.assertEqual(raw["citations"][0]["id"], message["message"])
            self.assertEqual(raw["citations"][0]["role"], "user")
            self.assertEqual(raw["citations"][0]["at"], message["at"])
            self.assertGreaterEqual(raw["citations"][0]["offset"], 768)
            self.assertTrue(worker.call(dict(request, readings=False))["hits"])
            self.assertFalse(worker.call(dict(request, excluded=["item-a"]))["hits"])
            self.assertFalse(worker.call(dict(request, allowed={"item-a": 6}))["hits"])
            self.assertFalse(worker.call(dict(self.request, readings=False))["hits"])
            self.assertTrue(worker.call(self.request)["hits"])
            old = view
            view = snapshot("second", dict(reading(), evidence={"U1": "换乘 X48B"}))
            view.documents, view.raw_items = old.documents, old.raw_items
            self.assertFalse(worker.call(self.request)["hits"])
            self.assertTrue(worker.call(request)["hits"])
            self.assertEqual(loads, [["item-a"]])
            view = snapshot("third")
            self.assertFalse(worker.call(request)["hits"])
            self.assertFalse(worker.shared.memory.items)

    def test_failed_encoder_keeps_authorized_literal_results_and_retries(self):
        view = snapshot("a", reading())
        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value="a")):
            with patch.object(self.encoder, "embed", side_effect=RuntimeError("Encoder offline")):
                hit, = worker.call(self.request)["hits"]
                self.assertEqual(hit["item"], "item-a")
            worker.maintain(view, wait=True)
            self.assertFalse(worker.shared.changes(view))

    def test_unchanged_input_skips_inventory_scan_until_a_new_preparation(self):
        view = snapshot("first", reading())
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker, \
             live_stamp(lambda: view):
            worker.maintain(view, wait=True)
            worker.maintain(view)
            with patch.object(worker.shared.memory, "needs_sync", wraps=worker.shared.memory.needs_sync) as scan:
                worker.maintain(view)
                scan.assert_not_called()
                view = snapshot("second", dict(reading(), summary="修改"))
                worker.maintain(view, wait=True)
                scan.assert_called_once()
                self.assertFalse(worker.shared.changes(view))

    def test_noop_scheduled_refresh_does_not_project_originals(self):
        view = snapshot()
        view.items["item-a"] = "one"
        view.metadata["item-a"] = dict(version=7)
        doc = dict(item="item-a", version=7, title="标题", note="", chunks=[dict(text="码头")])
        view.documents = lambda ids, **kw: [doc] if "item-a" in ids else []
        with (patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value=view.stamp),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder)):
            with patch.object(search_index.ReadingIndex, "sync", side_effect=AssertionError("Built text catalog")):
                search.sync(self.support, self.support / "archive")
            self.assertEqual(self.encoder.documents, ["标题", "码头"])
            with patch.object(view, "documents", side_effect=AssertionError("Unexpected full read")):
                search.sync(self.support, self.support / "archive")
            self.assertEqual(self.encoder.documents, ["标题", "码头"])

            view.items["item-b"] = "second"
            view.metadata["item-b"] = dict(version=7)

            def delta(ids, **kw):
                self.assertEqual(list(ids), ["item-b"])
                yield dict(doc, item="item-b", title="新增")

            view.documents = delta
            search.sync(self.support, self.support / "archive")
            self.assertEqual(self.encoder.documents, ["标题", "码头", "新增", "码头"])

    def test_missing_model_never_creates_a_store_and_prunes_changed_and_revoked_vectors(self):
        view = snapshot()
        for key in ("new", "stable", "revoked"):
            view.items[key] = "first"
            view.metadata[key] = dict(version=1, channel="manual")
        view.documents = lambda ids, **kw: (
            dict(item=k, version=view.metadata[k]["version"], title=k, note="", chunks=[]) for k in ids)
        self.encoder.installed = False
        request = dict(self.request, term="stable", allowed={"stable": 1, "new": 2})
        folder = self.support / "KristalRetrieval"
        with (patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
              live_stamp(lambda: view),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder)):
            with closing(search.DesktopSearch(self.support, self.encoder)) as reader:
                self.assertTrue(reader.call(request)["hits"])
            search.sync(self.support, Path(request["archive"]))
            self.assertFalse(folder.exists())
            self.encoder.installed = True
            search.sync(self.support, Path(request["archive"]))
            self.assertEqual(len(self.encoder.documents), 3)
            self.encoder.installed = False
            view.items.pop("revoked")
            view.metadata.pop("revoked")
            view.stamp = view.original_stamp = "edited"
            view.items["new"] = "second"
            view.metadata["new"]["version"] = 2
            with closing(search.DesktopSearch(self.support, self.encoder)) as reader:
                with patch.object(self.encoder, "embed", side_effect=AssertionError("Model uninstalled")):
                    hit, = reader.call(request)["hits"]
                    self.assertEqual(hit["item"], "stable")
                    self.assertEqual(reader.shared.memory.items, {"stable"})
                    self.assertEqual(dict(reader.shared.ready), {"stable": "first"})
                self.encoder.installed = True
                reader.maintain(view, wait=True)
                self.assertEqual(self.encoder.documents[3:], ["new"])
            self.encoder.installed = False
            view = snapshot("withdrawn")
            with patch.object(view, "documents", side_effect=AssertionError("Prune must not read payloads")):
                search.sync(self.support, Path(request["archive"]))
            with closing(sqlite3.connect(folder / "index/kristal.db")) as db:
                self.assertEqual(db.execute("select count(*) from kristal_vectors").fetchone()[0], 0)
            self.assertEqual(json.loads((folder / "inputs.json").read_text()), {})

    def test_scheduled_writer_yields_to_text_reader_after_one_batch(self):
        view = snapshot()
        for i in range(3):
            view.items[str(i)] = "one"
            view.metadata[str(i)] = dict(version=1)
        view.documents = lambda ids, **kw: (dict(item=k, version=1, title="Q98Y", note="", chunks=[]) for k in ids)
        with (closing(search.DesktopSearch(self.support, Embeddings())) as reader,
              patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value=view.stamp),
              patch.object(search_index, "BATCH", 1),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder)):
            encode = self.encoder.embed

            def contend(texts, **kw):
                self.assertFalse(reader.shared.acquire())
                self.assertTrue(reader.find(view, "Q98Y", set(view.items), 3))
                return encode(texts, **kw)

            with patch.object(self.encoder, "embed", side_effect=contend):
                self.assertEqual(search.sync(self.support, self.support / "archive"), "yielded")
            self.assertEqual(self.encoder.documents, ["Q98Y"])
            self.assertTrue(reader.shared.acquire())
            self.assertEqual(len(reader.shared.changes(view)), 2)

    def test_idle_reader_releases_owner_and_reopens_published_updates(self):
        view = snapshot("one", reading())
        with (closing(search.DesktopSearch(self.support, Embeddings())) as reader,
              patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
              live_stamp(lambda: view),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder)):
            self.assertTrue(reader.call(self.request)["hits"])
            self.assertEqual(search.sync(self.support, Path(self.request["archive"])), "busy")
            reader.idle()
            self.assertFalse(reader.shared.memory.connected)
            view = snapshot("two", dict(reading(), summary="新码头"))
            self.assertEqual(search.sync(self.support, Path(self.request["archive"])), "current")
            self.assertIn("行程调整\n新码头", self.encoder.documents)
            with patch.object(reader.shared.embedder, "embed", side_effect=AssertionError("No duplicate write")):
                self.assertTrue(reader.call(self.request)["hits"])
            self.assertEqual(dict(reader.shared.ready), view.items)

    def test_idle_waiter_releases_priority_marker(self):
        with (closing(search.DesktopSearch(self.support, self.encoder)) as writer,
              closing(search.DesktopSearch(self.support, Embeddings())) as reader):
            self.assertTrue(writer.shared.acquire(scheduled=True))
            self.assertFalse(reader.shared.acquire())
            self.assertTrue(writer.shared.requested())
            reader.idle()
            self.assertFalse(writer.shared.requested())

    def test_explicit_warm_after_idle_reopens_the_directory(self):
        view = snapshot("one", reading())
        with (closing(search.DesktopSearch(self.support, self.encoder)) as reader,
              patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value="one"),
              patch.object(self.encoder, "warm", create=True, return_value=True)):
            for _ in range(2):
                reader.call(dict(archive="/unused", warm=True))
                self.assertTrue(reader.wait_warm())
                self.assertTrue(reader.shared.memory.connected)
                reader.idle()
                self.assertFalse(reader.shared.memory.connected)

    def test_idle_during_inference_does_not_unlock_or_reopen_an_uncommitted_index(self):
        view = snapshot("base", reading())
        view.metadata["item-a"]["channel"] = "agents"
        started, resume = Event(), Event()
        embed = self.encoder.embed

        def slow(texts, **kwargs):
            started.set()
            resume.wait(5)
            return embed(texts, **kwargs)

        with (closing(search.DesktopSearch(self.support, self.encoder)) as reader,
              closing(search.DesktopSearch(self.support, Embeddings())) as challenger,
              patch.object(search.search_sources, "stamp", return_value="base"),
              patch.object(self.encoder, "embed", side_effect=slow),
              patch.object(search, "IMMEDIATE_TIMEOUT", 0)):
            try:
                reader.maintain(view)
                self.assertTrue(started.wait(2))
                reader.idle()
                self.assertFalse(challenger.shared.acquire(scheduled=True))
            finally:
                resume.set()
            reader.pending.result(timeout=3)
            reader.idle()
            self.assertTrue(challenger.shared.acquire(scheduled=True))
            self.assertEqual(dict(challenger.shared.ready), view.items)

    def test_grant_change_interrupts_next_batch_even_when_the_readings_still_match(self):
        view = snapshot("base", reading())
        view.readings["item-b"] = dict(reading(), item="item-b", id="second")
        view.items["item-b"] = "two"
        view.metadata["item-b"] = dict(version=7)
        live = view
        embed = self.encoder.embed

        def change_grant(texts, **kwargs):
            nonlocal live
            live = SimpleNamespace(**(vars(view) | dict(stamp="grant", original_stamp="new grant")))
            return embed(texts, **kwargs)

        with (closing(search.DesktopSearch(self.support, self.encoder)) as reader,
              patch.object(search.search_sources, "snapshot", side_effect=lambda *_: live),
              live_stamp(lambda: live),
              patch.object(search_index, "BATCH", 1),
              patch.object(self.encoder, "embed", side_effect=change_grant)):
            with self.assertRaises(search.search_sources.RevisionChanged):
                reader.maintain(view, wait=True)
            self.assertEqual(set(reader.shared.ready), {"item-a"})

    def test_incremental_readings_do_not_starve_other_batches(self):
        # One L2 is revised after every unrelated publication. A whole-inventory
        # retry budget of three must not cap the number of stable documents.
        def inventory(generation):
            view = snapshot(str(generation))
            view.original_stamp = "stable"
            view.raw_items = {}
            for key in ("a", "b", "c", "d", "e", "f", "moving"):
                summary = str(generation) if key == "moving" else key
                view.items[key] = "rev-" + summary
                view.metadata[key] = dict(version=7)
                view.readings[key] = dict(reading(), id=key, item=key, summary=summary)
            return view

        view = inventory(0)
        encode = self.encoder.embed

        def update(texts, **kwargs):
            nonlocal view
            if int(view.stamp) < 6:
                view = inventory(int(view.stamp) + 1)
            return encode(texts, **kwargs)

        with (patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
              live_stamp(lambda: view),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder),
              patch.object(search_index, "BATCH", 1),
              patch.object(self.encoder, "embed", side_effect=update)):
            search.sync(self.support, self.support / "archive")
            self.assertEqual(json.loads((self.support / "KristalRetrieval/inputs.json").read_text()), view.items)
            self.assertEqual([t for t in self.encoder.documents if t.startswith("行程调整")],
                             ["行程调整\n" + k for k in ("a", "b", "c", "d", "e", "f", "6")])

    def test_slow_local_inventory_cannot_starve_first_snapshot_during_l2_updates(self):
        with patch.object(sys, "path", [str(ROOT / "Tests"), *sys.path]):
            from test_search_sources import Sources

        fixture = Sources()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        turns = [dict(role="user", text="A synthetic question", at=1780201012)]
        item = fixture.put("sample", channel="agents", source="Codex", kind="conversation",
                           text="我\n" + turns[0]["text"], turns=turns)
        revision = "initial"

        def local_rows(support):
            nonlocal revision
            revision = "updated"
            yield dict(item="other", kind="photo", channel="media", version=1, chunks=["ferry"])

        local = SimpleNamespace(stamp=lambda *_: "local", rows=local_rows)
        sources = search.search_sources
        with (patch.object(sources.session_readings, "snapshot", side_effect=lambda *_: (revision, [])),
              patch.object(sources.session_readings, "stamp", side_effect=lambda *_: revision)):
            view = fixture.snapshot(sources=(local,))
            self.assertEqual(view.stamp, fixture.stamp(sources=(local,)))
            revision = "again"
            with self.assertRaises(sources.RevisionChanged):
                list(view.documents([item]))
            self.assertEqual(len(list(view.documents([item], include_readings=False))), 1)
            with fixture.policy:
                fixture.policy.execute("insert into policy values('agents','off')")
            with self.assertRaises(sources.RevisionChanged):
                list(view.documents([item], include_readings=False))

    def test_prefetched_reading_is_rechecked_before_the_next_batch(self):
        def inventory(version):
            view = snapshot("base", reading())
            view.stamp = version
            view.items["item-b"] = version
            view.metadata["item-b"] = dict(version=7)
            view.readings["item-b"] = dict(reading(), id="other", item="item-b", summary=version)
            return view

        view = inventory("before")
        encode = self.encoder.embed

        def update(texts, **kwargs):
            nonlocal view
            view = inventory("after")
            return encode(texts, **kwargs)

        with (patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
              live_stamp(lambda: view),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder),
              patch.object(search_index, "MAX_WINDOWS", 2),
              patch.object(self.encoder, "embed", side_effect=update)):
            search.sync(self.support, self.support / "archive")
        self.assertNotIn("行程调整\nbefore", self.encoder.documents)
        self.assertIn("行程调整\nafter", self.encoder.documents)

    def test_continuous_updates_are_pending_then_resume_without_reencoding_stable_rows(self):
        def inventory(generation):
            view = snapshot(str(generation), dict(reading(), summary=str(generation)))
            view.original_stamp = "same originals"
            view.items["item-b"] = "stable"
            view.metadata["item-b"] = dict(version=7)
            view.readings["item-b"] = dict(reading(), id="other", item="item-b", summary="stable")
            return view

        view = inventory(0)
        embed = self.encoder.embed

        def advance(texts, **kw):
            nonlocal view
            view = inventory(int(view.stamp) + 1)
            return embed(texts, **kw)

        with (patch.object(search.search_sources, "snapshot", side_effect=lambda *_: view),
              live_stamp(lambda: view),
              patch.object(search_index, "LocalEmbeddings", return_value=self.encoder)):
            with patch.object(self.encoder, "embed", side_effect=advance):
                self.assertEqual(search.sync(self.support, self.support / "archive"), "pending")
            self.assertEqual(json.loads((self.support / "KristalRetrieval/inputs.json").read_text()),
                             {"item-b": "stable"})
            self.assertEqual(search.sync(self.support, self.support / "archive"), "current")
            self.assertEqual(self.encoder.documents.count("行程调整\nstable"), 1)
            self.assertEqual(json.loads((self.support / "KristalRetrieval/inputs.json").read_text()), view.items)

    def test_raw_turn_semantic_hit_reuses_original_vectors_across_l2_updates(self):
        view = snapshot("a", reading())
        view.raw_items = {"item-a": "original"}
        message = dict(message="turn-000000002", at="2026-02-01T01:02:03+00:00", role="assistant",
                       offset=0, text="西门通行")
        view.readings["item-a"]["evidence"]["U1"] = "通行证代号 W78T。"
        view.documents = lambda ids, **kw: [dict(item="item-a", version=7, title="", note="", chunks=[message])]
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            self.assertTrue(worker.shared.acquire())
            worker.shared.sync(view)
            hit, = worker.find(view, "日落方向的入口", {"item-a"}, 3)
            self.assertTrue(hit["raw"])
            self.assertEqual(hit["excerpt"], message["text"])
            self.assertEqual(hit["citations"][0]["id"], message["message"])
            self.assertEqual(self.encoder.documents.count(message["text"]), 1)
            newer = snapshot("b", dict(view.readings["item-a"], summary="换乘码头"))
            newer.raw_items = view.raw_items
            newer.documents = view.documents
            worker.shared.sync(newer)
            self.assertEqual(self.encoder.documents.count(message["text"]), 1)
            self.assertTrue(worker.find(newer, "日落方向的入口", {"item-a"}, 3, readings=False))

    def test_timeout_and_connection_error_keep_text_until_reconnect(self):
        view = snapshot("a", reading())
        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value="a")):
            memory = worker.shared.memory
            with patch.object(memory, "connect", side_effect=OSError("Unavailable")):
                self.assertTrue(worker.call(self.request)["hits"])
                self.assertFalse(memory.connected)
            with patch.object(self.encoder, "embed", side_effect=TimeoutError("Timeout")):
                self.assertTrue(worker.call(self.request)["hits"])
                self.assertTrue(memory.connected)
                self.assertTrue(worker.shared.changes(view))
            self.assertTrue(worker.call(dict(self.request, term="乘船"))["hits"])
            self.assertFalse(worker.shared.changes(view))

    def test_multi_turn_evidence_keeps_the_primary_excerpt_and_locator_first(self):
        row = reading()
        row["evidence"]["A2"] = "补充确认 W78T。"
        row["citations"]["A2"] = dict(row["citations"]["U1"], id="turn-2", role="assistant")
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            hit, = worker.find(snapshot("a", row), "W78T", {"item-a"}, 3)
            self.assertEqual(hit["excerpt"], row["evidence"]["A2"])
            self.assertEqual([c["id"] for c in hit["citations"]], ["turn-2", "turn-1"])

    def test_quote_only_paraphrase_and_exact_tail_locate_the_right_turn(self):
        row = reading()
        row["summary_refs"] = ["U2"]
        row["evidence"]["U2"] = "行程计划"
        row["citations"]["U2"] = dict(row["citations"]["U1"], id="turn-2")
        row["evidence"]["U1"] = "排队。" * 370 + row["evidence"]["U1"]
        view = snapshot("v1", row)
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            worker.shared.acquire()
            worker.shared.sync(view)
            for term in ("日落方向的入口", "W78T"):
                hit, = worker.find(view, term, {"item-a"}, 3)
                self.assertIn("W78T", hit["excerpt"])
                self.assertEqual(hit["kind"], "引文")
                self.assertEqual([c["id"] for c in hit["citations"]], ["turn-1"])
            self.assertTrue(all(0 < len(t) <= 480 for t in self.encoder.documents))
            self.assertFalse(worker.shared.sync(view)["updated"])
            row["evidence"]["U1"] = "只谈行程。"
            revised = snapshot("v2", row)
            self.assertEqual(worker.shared.sync(revised)["updated"], 1)
            self.assertFalse(worker.find(revised, "日落方向的入口", {"item-a"}, 3))

    def test_quote_window_keeps_boundary_text_and_does_not_mix_sources(self):
        row = reading()
        row["evidence"] = {"U1": "云" * 478 + "出差票据保存三年" + "雨" * 500, "A1": "另一个人"}
        parts = search.passages(row)
        self.assertTrue(any("出差票据保存三年" in p["text"] and p["refs"] == ["U1"] for p in parts))
        self.assertEqual([p["text"] for p in parts if p["refs"] == ["A1"]], ["另一个人"])
        blocks, = search_index.documents(snapshot("rev", row), ["item-a"])
        self.assertEqual(blocks["chunks"], [p["text"] for p in parts])

    def test_unstable_readings_do_not_clear_previous_progress(self):
        view = snapshot("published", reading())
        transient = snapshot("moving", reading())
        transient.readings.clear()
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            worker.shared.acquire()
            worker.shared.sync(view)
            with self.assertRaises(search.search_sources.RevisionChanged):
                worker.shared.sync(transient, reconcile=lambda: False)
            self.assertFalse(worker.shared.changes(view))
            self.assertEqual(worker.shared.sync(view)["unchanged"], 1)
            self.assertFalse(worker.find(transient, "乘船", {"item-a"}, 3))

    def test_partial_refresh_retains_but_never_serves_the_next_changed_batch(self):
        first, second = reading(), dict(reading(), item="item-b", id="reading-b")
        view = snapshot("a", first)
        view.metadata["item-b"] = {"version": 7}
        view.items["item-b"] = "a"
        view.readings["item-b"] = second
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            worker.shared.acquire()
            worker.shared.sync(view)
            revised = SimpleNamespace(**vars(view))
            revised.items = {"item-a": "b", "item-b": "b"}
            revised.readings = {k: dict(r, summary="日程变动") for k, r in view.readings.items()}
            with patch.object(search_index, "BATCH", 1), self.assertRaises(search.search_sources.RevisionChanged):
                worker.shared.sync(revised, reconcile=lambda: worker.shared.ready["item-a"] == "a")
            self.assertEqual(worker.shared.memory.items, set(view.items))
            self.assertEqual(worker.shared.changes(revised), ["item-b"])
            self.assertFalse(worker.find(revised, "乘船", {"item-b"}, 3))
            self.assertEqual(worker.shared.sync(view)["updated"], 1)
            self.assertEqual(worker.shared.changes(view), [])

    def test_small_session_edit_never_blocks_search_of_a_current_record(self):
        other = dict(reading(), id="reading-b", item="item-b")
        view = snapshot("a", reading())
        view.metadata["item-b"] = {"version": 7, "subtype": "agent.session"}
        view.items["item-b"] = "a"
        view.readings["item-b"] = other
        started, resume = Event(), Event()
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            worker.shared.acquire()
            worker.shared.sync(view)
            view.items["item-b"] = "edited"
            other["summary"] = "换一天去"
            encode = self.encoder.embed
            def slow(texts, *, query=False, instruct=""):
                if not query:
                    started.set()
                    resume.wait(8)
                return encode(texts, query=query, instruct=instruct)
            with patch.object(self.encoder, "embed", side_effect=slow), \
                 patch.object(search.search_sources, "stamp", return_value="a"), ThreadPoolExecutor(1) as caller:
                try:
                    task = caller.submit(worker.maintain, view)
                    self.assertTrue(started.wait(3))
                    task.result(timeout=1)
                    hits = worker.find(view, "乘船", set(view.items), 3)
                    self.assertEqual([h["item"] for h in hits], ["item-a"])
                finally:
                    resume.set()
                worker.maintain(view, wait=True)
            self.assertFalse(worker.shared.changes(view))

    def test_warm_ack_is_immediate_and_first_search_rechecks_scope(self):
        view = snapshot("first", reading())
        started, resume = Event(), Event()

        def slow(*args):
            started.set()
            resume.wait(3)
            return view

        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", side_effect=slow) as load,
              patch.object(search.search_sources, "stamp", return_value=view.stamp),
              patch.object(self.encoder, "warm", create=True, return_value=True) as warm,
              ThreadPoolExecutor(1) as caller):
            try:
                for _ in range(2):
                    ack = caller.submit(worker.call, dict(archive="/unused", warm=True)).result(timeout=1)
                    self.assertFalse(ack["ready"])
                self.assertTrue(started.wait(1))
                self.assertEqual(load.call_count, 1)
            finally:
                resume.set()
            self.assertTrue(worker.wait_warm())
            warm.assert_called_once_with()
            self.assertFalse(self.encoder.queries or self.encoder.documents)
            self.assertFalse(worker.call(dict(self.request, allowed={}))["hits"])
            self.assertTrue(worker.call(self.request)["hits"])
            self.assertEqual(load.call_count, 1)
            with patch.object(search.search_sources, "stamp", return_value="removed"), \
                 patch.object(search.search_sources, "snapshot", return_value=snapshot("removed")):
                self.assertFalse(worker.call(self.request)["hits"])

    def test_empty_snapshot_never_launches_encoder_for_warmup(self):
        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", return_value=snapshot()),
              patch.object(self.encoder, "warm", create=True) as warm):
            self.assertFalse(worker.call(dict(archive="/unused", warm=True))["ready"])
            self.assertFalse(worker.wait_warm())
            warm.assert_not_called()
            self.assertFalse(self.encoder.queries or self.encoder.documents)

    def test_first_paraphrase_waits_for_small_initial_write_only_on_text_miss(self):
        view = snapshot("first", reading())
        resume = Event()
        encode = self.encoder.embed

        def slow(texts, *, query=False, instruct=""):
            if not query:
                resume.wait(4)
            return encode(texts, query=query, instruct=instruct)

        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value=view.stamp),
              patch.object(search, "IMMEDIATE_TIMEOUT", 0.01),
              patch.object(self.encoder, "embed", side_effect=slow),
              ThreadPoolExecutor(1) as caller):
            try:
                self.assertTrue(caller.submit(worker.call, self.request).result(timeout=1)["hits"])
                request = dict(self.request, term="日落方向")
                reply = caller.submit(worker.call, request)
                with self.assertRaises(TimeoutError):
                    reply.result(timeout=0.05)
            finally:
                resume.set()
            self.assertEqual(reply.result(timeout=2)["hits"][0]["kind"], "引文")
            self.assertEqual(self.encoder.queries, ["日落方向"])

    def test_slow_immediate_update_keeps_text_searchable_and_finishes_once(self):
        view = snapshot()
        view.items["item-a"] = "first"
        view.metadata["item-a"] = dict(version=7, channel="manual")
        view.documents = lambda ids, **kw: [dict(item="item-a", version=7, title="码头 Q98Y", note="", chunks=[])]
        started, resume = Event(), Event()
        encode = self.encoder.embed

        def slow(texts, *, query=False, instruct=""):
            if not query:
                started.set()
                resume.wait(5)
            return encode(texts, query=query, instruct=instruct)

        with (closing(search.DesktopSearch(self.support, self.encoder)) as worker,
              patch.object(search.search_sources, "snapshot", return_value=view),
              patch.object(search.search_sources, "stamp", return_value=view.stamp),
              patch.object(search, "IMMEDIATE_TIMEOUT", 0.02),
              patch.object(search, "INITIAL_INDEX_TIMEOUT", 0.05),
              patch.object(self.encoder, "embed", side_effect=slow),
              ThreadPoolExecutor(1) as caller):
            try:
                first = caller.submit(worker.call, dict(self.request, term="码头"))
                self.assertTrue(started.wait(2))
                self.assertTrue(first.result(timeout=1)["hits"])
                pending = worker.pending
                self.assertFalse(pending.done())
                self.assertTrue(caller.submit(worker.call, dict(self.request, term="Q98Y")).result(timeout=1)["hits"])
                self.assertIs(worker.pending, pending)
                missed = dict(self.request, term="乘船")
                self.assertEqual(caller.submit(worker.call, missed).result(timeout=1)["hits"], [])
                with patch.object(search, "wait_for", side_effect=AssertionError("Renewed startup budget")):
                    self.assertEqual(caller.submit(worker.call, missed).result(timeout=1)["hits"], [])
                self.assertFalse(self.encoder.queries)
                complete = caller.submit(worker.maintain, view, wait=True)
                with self.assertRaises(TimeoutError):
                    complete.result(timeout=0.05)
            finally:
                resume.set()
            complete.result(timeout=2)
            self.assertIsNone(worker.pending)
            self.assertEqual(self.encoder.documents, ["码头 Q98Y"])
            self.assertTrue(worker.call(dict(self.request, term="乘船"))["hits"])

    def test_partial_codes_cannot_fill_the_lexical_pool(self):
        rows = {f"other-{i}": dict(reading(), id=f"row-{i}", item=f"other-{i}",
                                   evidence={"U1": "W78T-1 延迟"}) for i in range(50)}
        rows["item-a"] = reading()
        catalog = search.ReadingCatalog(rows)
        self.addCleanup(catalog.close)
        self.assertEqual([r["item"] for r in catalog.search("W78T")], ["item-a"])

    def test_changing_frequent_queries_never_reingests_readings(self):
        terms = ("灯塔", "渡轮", "海湾")
        rows = {f"item-{i}": dict(reading(), id=f"row-{i}", item=f"item-{i}", summary=f"明天去{term}")
                for i, term in enumerate(terms * 50)}
        with closing(search.ReadingCatalog(rows)) as catalog, \
             patch.object(Memory, "ingest", autospec=True, side_effect=Memory.ingest) as ingest:
            for term in terms:
                hits = catalog.search(term)
                self.assertTrue(hits)
                self.assertTrue(all(term in hit["match"]["text"] for hit in hits))
            self.assertEqual(ingest.call_count, 0)

    def test_hidden_readings_cannot_crowd_out_the_only_visible_match(self):
        rows = {f"other-{i}": dict(reading(), id=f"row-{i}", item=f"other-{i}") for i in range(60)}
        rows["item-a"] = reading()
        with closing(search.ReadingCatalog(rows)) as catalog:
            self.assertTrue(catalog.search("码头", set(rows) - {"item-a"}))
            self.assertEqual([r["item"] for r in catalog.search("码头", {"item-a"})], ["item-a"])
            self.assertFalse(catalog.search("码头", set()))

    def test_desktop_restores_previous_snapshot_after_invalid_reading(self):
        original = snapshot("a", reading())
        broken = snapshot("b", dict(reading(), citations={}))
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            first, = worker.find(original, "W78T", {"item-a"}, 3)
            with self.assertRaises(ValueError):
                worker.find(broken, "W78T", {"item-a"}, 3)
            with self.recall_route("W78T") as segments:
                restored, = worker.find(original, "W78T", {"item-a"}, 3)
            self.assertIn(restored["segment"], segments)
            self.assertEqual(restored["excerpt"], first["excerpt"])
            self.assertEqual(restored["citations"], first["citations"])

    def test_revised_reading_replaces_quotes_without_changing_item_version(self):
        previous = snapshot("first", reading())
        row = reading()
        row["evidence"]["U1"] = "通行证改为 G86Q。"
        row["citations"]["U1"]["id"] = "turn-2"
        revised = snapshot("second", row)
        with closing(search.DesktopSearch(self.support, self.encoder)) as worker:
            old, = worker.find(previous, "W78T", {"item-a"}, 3)
            self.assertEqual(old["citations"][0]["id"], "turn-1")
            self.assertFalse(worker.find(revised, "W78T", {"item-a"}, 3))
            new, = worker.find(revised, "G86Q", {"item-a"}, 3)
            self.assertEqual(new["excerpt"], row["evidence"]["U1"])
            self.assertEqual([c["id"] for c in new["citations"]], ["turn-2"])


def fixture():
    """A completed reading with a title that does not appear in the underlying transcript."""
    sys.path.insert(0, str(ROOT / "Tests"))
    from test_archive import archive, capture
    from test_session_memory import Model, worker

    support = Path(os.environ["PERSONOS_HOME"])
    if support.parent.parent != ROOT / ".build" or not support.parent.name.startswith("smoke."):
        raise RuntimeError("Isolated home required")
    route = support / "Runtime/session-memory/release.test/Scripts/session_memory/route.json"
    route.parent.mkdir(parents=True)
    (route.parents[3] / "current").symlink_to(route.parents[2])
    route.write_text(json.dumps(dict(model="fictional", endpoint="a" * 64)))
    route.chmod(0o600)
    with closing(sqlite3.connect(support / "PersonOS.sqlite3")) as db:
        db.executescript("create table policy(key text primary key,value text); insert into policy values('chat','off');")
    root = support / ".kristal"
    line = "今天确定用海洋配色来做第二版图案。"
    row = capture("test-session", kind="conversation", title="配色记录", text="我\n" + line, source="Codex",
                  turns=[dict(role="user", text=line, at=1780201012.0)])
    archive.request(root, dict(op="put", capture=row, channel="agents"))
    with archive.Kristal(app=archive.APP, data_dir=root, storage="sqlite", pipeline="off",
                         llm_provider="mock", log_level="ERROR") as k:
        entry = archive.existing(k, "test-session")
    scope = worker.state(support, root)
    model = "fictional/" + "a" * 64
    with closing(worker.open_db(support / "TiMem/sessions")) as db:
        jobs = worker.reconcile(db, [entry], scope.devices, worker.digest([scope.stamp, model]), model,
                                lambda: True, access=scope.access)
        if not worker.finish(db, jobs[0], Model(), lambda: True):
            raise ValueError("Incomplete fixture")


if __name__ == "__main__":
    if sys.argv[1:] == ["--fixture"]:
        fixture()
    else:
        unittest.main()
