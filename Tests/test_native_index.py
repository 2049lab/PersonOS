"""Exercise Kristal's durable SQLite passage vectors with fictional documents."""
from __future__ import annotations

import os
import sqlite3
import subprocess
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event
from unittest.mock import patch

import kristal
from kristal.infrastructure.memory_frameworks.passage_vectors import PassageVectors
from kristal.infrastructure.storage.mysql.standalone import SqlVectorIndex
from kristal.infrastructure.storage.mysql.vector_cache import VectorCache


class Embeddings:
    dim = 3

    def __init__(self):
        self.writes = []
        self.queries = []
        self.instructions = []
        self.fail = False

    def embed(self, texts, *, query=False, instruct=""):
        if query:
            self.instructions.append(instruct)
            self.queries.extend(texts)
        else:
            self.writes.append(list(texts))
            if self.fail:
                raise RuntimeError("Offline")
        space = {"ocean": [1, 0, 0], "boat": [1, 0, 0], "train": [0, 1, 0],
                 "ticket": [0, 1, 0], "star": [0, 0, 1], "compass": [0.8, 0.6, 0]}
        return [space[t] for t in texts]


def doc(item, *chunks, version=1):
    return dict(item=item, version=version, chunks=list(chunks))


class PassageVectorsTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.provider = Embeddings()
        self.docs = [doc("a", "train", "boat", version=5), doc("b", "compass")]

    def open(self, model_id="fixture-v1"):
        return PassageVectors(self.root, self.provider, model_id=model_id)

    def vector_count(self):
        with closing(sqlite3.connect(self.root / "kristal.db")) as db:
            return db.execute("SELECT count(*) FROM kristal_vectors").fetchone()[0]

    def test_sql_cache_and_persistence(self):
        with self.open() as index:
            self.assertEqual(index.sync(self.docs)["updated"], 2)
            self.assertEqual(self.provider.writes, [["train", "boat", "compass"]])
            self.assertEqual(self.vector_count(), 3)
            with patch.object(SqlVectorIndex, "search", autospec=True, side_effect=SqlVectorIndex.search) as route, \
                    patch.object(VectorCache, "read", autospec=True, side_effect=VectorCache.read) as cache:
                hits = index.query("ocean")
                route.assert_called_once()
                cache.assert_called_once()
                self.assertEqual(len(self.provider.instructions), 1)
                self.assertIn("conversation passages", self.provider.instructions[0])
            self.assertEqual([(r["item"], r["version"], r["chunk"]) for r in hits], [("a", 5, 1), ("b", 1, 0)])
            self.assertAlmostEqual(hits[1]["score"], 0.8, places=5)
            self.assertEqual(len({h["segment"] for h in hits}), 2)
            self.assertEqual(index.query("ocean", limit=1, allowed={"b"}), hits[1:])
            self.assertFalse(index.query("ocean", allowed=set()))
            self.assertEqual(index.sync(self.docs[::-1])["unchanged"], 2)
        self.provider.writes.clear()
        with self.open() as index:
            self.assertEqual(index.query("ocean"), hits)
            index.sync(self.docs)
            self.assertEqual(index.query("ticket")[0]["chunk"], 0)
            self.assertFalse(self.provider.writes)
            self.assertEqual(self.provider.queries[-2:], ["ocean", "ticket"])

    def test_updates_withdrawals_and_model_changes(self):
        with self.open() as index:
            index.sync(self.docs)
            original = index.query("ocean")
        self.provider.writes.clear()
        with self.open() as index:
            revised = [doc("a", "star", version=6), self.docs[1]]
            index.sync(revised)
            self.assertEqual(self.provider.writes, [["star"]])
            self.assertEqual(index.query("ocean"), original[1:])
            self.assertEqual(index.query("star")[0]["version"], 6)
            self.assertEqual(index.sync(revised[:1])["removed"], 1)
            self.assertFalse(index.query("ocean"))
        with self.open() as index:
            self.assertFalse(index.query("ocean"))
            # Same original version, updated projection.
            index.sync([doc("a", "boat", version=6)])
            self.assertFalse(index.query("star"))
            self.assertEqual(index.query("ocean")[0]["version"], 6)
        with self.open("fixture-v2") as index:
            self.assertFalse(index.query("ocean"))
            index.sync(self.docs)
            self.assertEqual(len(index.query("ocean")), 2)
            index.sync([])
            self.assertEqual(self.vector_count(), 0)
        with self.open("fixture-v2") as index:
            self.assertFalse(index.query("ocean"))

    def test_missing_sql_write_is_not_published_and_can_be_replayed(self):
        with self.open() as index:
            with patch.object(SqlVectorIndex, "replace", autospec=True, return_value=None) as write:
                with self.assertRaisesRegex(RuntimeError, "Missing Kristal vector write"):
                    index.sync(self.docs[:1])
                write.assert_called_once()
            self.assertFalse(index.items)
            self.assertFalse(index.query("ocean"))
            self.assertEqual(self.vector_count(), 0)
        with self.open() as index:
            index.sync(self.docs[:1])
            self.assertEqual(index.query("ocean")[0]["item"], "a")
            self.assertEqual(self.vector_count(), 2)

    def test_warm_queries_reuse_decoded_vectors_until_withdrawal(self):
        loads = []
        read = VectorCache.read

        def trace(cache, db, scope, load):
            def record(ids, resume):
                self.assertIsNone(resume)
                loads.append(None if ids is None else set(ids))
                return load(ids, resume)
            return read(cache, db, scope, record)

        with self.open() as index, patch.object(VectorCache, "read", trace):
            index.sync(self.docs)
            self.assertEqual(index.query("ocean")[0]["item"], "a")
            self.assertEqual(index.query("ticket")[0]["item"], "a")
            self.assertEqual(loads, [None])
            index.sync(self.docs[1:])
            self.assertEqual(self.vector_count(), 1)
            self.assertEqual([r["item"] for r in index.query("ocean")], ["b"])
            self.assertEqual(len(loads), 2)
            self.assertEqual(len(loads[1]), 1)

    def test_failed_batch_resumes_without_reembedding_unchanged_rows(self):
        with self.open() as index:
            index.sync(self.docs)
            self.provider.fail = True
            changed = [doc("a", "star", version=7), self.docs[1]]
            with self.assertRaises(RuntimeError):
                index.sync(changed)
            self.assertEqual([h["item"] for h in index.query("ocean")], ["b"])
        self.provider.fail = False
        self.provider.writes.clear()
        with self.open() as index:
            self.assertEqual(index.items, {"b"})
            self.assertEqual([h["item"] for h in index.query("ocean")], ["b"])
            index.sync(changed)
            self.assertEqual(self.provider.writes, [["star"]])
            self.assertEqual(index.query("star")[0]["version"], 7)

    def test_confirmed_unchanged_items_and_scoped_limit(self):
        with self.open() as index:
            documents = [doc(str(n), "boat", "boat") for n in range(104)]
            documents.append(doc("hidden-behind-other-hits", "compass"))
            index.sync(documents)
            self.assertEqual(len(index.items), 105)
            self.assertEqual(len(index.query("ocean", limit=150)), 105)
            self.assertEqual(self.provider.queries, ["ocean"])
            self.assertEqual(index.query("ocean", limit=1, allowed={"hidden-behind-other-hits"})[0]["item"],
                             "hidden-behind-other-hits")
            with self.assertRaises(ValueError):
                index.sync([], retain={"unknown"})
            self.provider.writes.clear()
            index.sync([], retain={"98", "99"})
            self.assertFalse(self.provider.writes)
            self.assertEqual(index.items, {"98", "99"})
            self.assertEqual({r["item"] for r in index.query("ocean")}, {"98", "99"})

    def test_no_plaintext_persistence(self):
        source = "Private source with a single blue umbrella 76193"
        question = "Private retrieval request 45213"
        with patch.object(self.provider, "embed", return_value=[[1., 0., 0.]]), self.open() as index:
            index.sync([doc("placeholder", source)])
            self.assertTrue(index.query(question))
        for file in self.root.rglob("*"):
            if file.is_file():
                contents = file.read_bytes()
                self.assertNotIn(source.encode(), contents)
                self.assertNotIn(question.encode(), contents)

    def test_reopen_after_abrupt_exit_between_vector_commit_and_publication(self):
        code = """
import json, os, sys
from pathlib import Path
sys.path[:0] = sys.argv[1:3]
from test_native_index import PassageVectors, Embeddings, doc
with PassageVectors(Path(sys.argv[3]), Embeddings(), model_id='fixture-v1') as index:
    replace = Path.replace
    def stop_before_publication(path, target):
        if target.name == 'manifest.json' and 'a' in json.loads(path.read_bytes())['active']:
            os._exit(77)
        return replace(path, target)
    Path.replace = stop_before_publication
    index.sync([doc('a', 'boat')])
"""
        package = Path(kristal.__file__).resolve().parents[1]
        child = subprocess.run([sys.executable, "-IB", "-c", code, str(Path(__file__).resolve().parent),
                                str(package), str(self.root)],
                               cwd=self.root, env={"HOME": str(self.root), "PATH": os.defpath}, timeout=30,
                               capture_output=True, text=True)
        self.assertEqual(child.returncode, 77, child.stderr)
        self.assertEqual(self.vector_count(), 1)
        with self.open() as index:
            self.assertFalse(index.items)
            self.assertFalse(index.query("ocean"))
            index.sync([doc("a", "boat")])
            self.assertEqual(len(index.query("ocean")), 1)
            self.assertEqual(self.vector_count(), 1)

    def test_reader_can_search_while_an_update_is_embedding(self):
        started, resume = Event(), Event()
        embed = self.provider.embed

        def pause(texts, *, query=False, instruct=""):
            if not query:
                started.set()
                if not resume.wait(10):
                    raise TimeoutError("Reader blocked during sync")
            return embed(texts, query=query, instruct=instruct)

        with self.open() as index, ThreadPoolExecutor(max_workers=2) as pool:
            index.sync(self.docs)
            with patch.object(self.provider, "embed", side_effect=pause):
                update = pool.submit(index.sync, [doc("a", "star", version=6), self.docs[1]])
                try:
                    self.assertTrue(started.wait(5))
                    result = pool.submit(index.query, "ocean").result(timeout=3)
                    self.assertEqual([h["item"] for h in result], ["b"])
                finally:
                    resume.set()
                update.result(timeout=30)

    def test_invalid_snapshot_cannot_withdraw_other_items(self):
        with self.open() as index:
            index.sync(self.docs)
            with self.assertRaises(ValueError):
                index.sync([self.docs[0], self.docs[0]])
            self.assertEqual(len(index.query("ocean")), 2)


if __name__ == "__main__":
    unittest.main()
