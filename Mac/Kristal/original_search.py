"""One authorized Kristal context for desktop and Agent. See docs/shared-retrieval.md."""
from __future__ import annotations

import json
import os
import re
import select
import signal
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))
if LIB.parent.name == "Mac":
    sys.path.insert(1, str(LIB.parents[1] / "Scripts/session_memory"))

import search_sources
from retrieval import ReadingIndex as ReadingCatalog
from search_index import SharedIndex, documents, passages


def cited(row, match, term=None):
    citations = [row["citations"][key] for key in match["refs"]]
    if not citations:
        raise ValueError("Missing reading source")
    excerpt = match["text"]
    if term and len(excerpt) > 240:
        # Keep a literal identifier in view even deep in an older, long quotation.
        found = re.search(re.escape(term), excerpt, re.IGNORECASE)
        if found:
            width = max(240, len(term))
            start = max(0, min(found.start() - (width - len(term)) // 2, len(excerpt) - width))
            excerpt = excerpt[start:start + width]
        else:
            excerpt = excerpt[:240]
    return dict(kind=match["kind"], excerpt=excerpt, citations=citations)


class DesktopSearch:
    """Keep queries scoped and independent of the asynchronous initial backfill."""

    def __init__(self, support, embedder=None):
        self.support = support
        self.catalog = ReadingCatalog()
        self.shared = SharedIndex(support, embedder, catalog=self.catalog)
        self.pool = ThreadPoolExecutor(2, thread_name_prefix="retrieval")
        self.pending = self.view = None
        self.archive = None
        self.stopping = False

    def close(self):
        self.stopping = True
        self.pool.shutdown(wait=True)
        self.shared.close()

    def snapshot(self):
        if self.view is None or self.view.stamp != search_sources.stamp(self.support, self.archive):
            self.view = search_sources.snapshot(self.support, self.archive)
        return self.view

    def maintain(self, view, *, wait=False):
        self.shared.prepare(view)
        if self.pending:
            if not self.pending.done() and not wait:
                return
            done, self.pending = self.pending, None
            done.result()
        if not self.shared.acquire():
            return
        changed = self.shared.changes(view)
        if not changed and self.shared.memory.items | self.shared.skipped.keys() == view.items.keys():
            return
        # Refreshing a single long session can require tens of model calls. Let searches
        # use other current records while it is being updated. Keep new notes read-after-write.
        immediate = len(changed) <= 8 and (
            not self.shared.ready or all(view.metadata[i].get("channel") == "manual" for i in changed)
        )
        self.pending = self.pool.submit(
            self.shared.sync_vectors, view, reconcile=lambda: (
                not self.stopping and view.stamp == search_sources.stamp(self.support, self.archive)))
        if wait or immediate:
            task, self.pending = self.pending, None
            task.result()

    def call(self, request):
        term = request["term"].strip()
        limit = min(20, request["limit"])
        if not term or len(term) > 256 or limit < 1 or term.startswith(("#", "＃")):
            return dict(hits=[])
        archive = Path(request["archive"])
        if self.archive is not None and self.archive != archive:
            raise ValueError("Cannot switch archive within a search session")
        self.archive = archive
        for _ in range(2):
            try:
                view = self.snapshot()
                self.maintain(view)
                allowed = {k for k, v in request["allowed"].items()
                           if k in view.metadata and view.metadata[k]["version"] == v}
                allowed.difference_update(request["excluded"])
                if not request["readings"]:
                    allowed.difference_update(view.readings)
                hits = self.find(view, term, allowed, limit)
                if view.stamp == search_sources.stamp(self.support, self.archive):
                    return dict(hits=hits)
            except search_sources.RevisionChanged:
                self.view = None
        return dict(hits=[])

    def find(self, view, term, allowed, limit):
        self.shared.prepare(view)
        scope = {item: view.items[item] for item in allowed if item in view.items}
        hits = self.shared.memory.context(term, allowed=scope, executor=self.pool, limit=limit)
        details, anchors = {}, {}
        for hit in hits:
            item, vector = hit.item, hit.vector
            if item not in scope or hit.version != view.metadata[item]["version"] or not hit.segment:
                continue
            row = view.readings.get(item)
            if hit.part is not None:
                info = cited(row, self.catalog.match(hit)["match"], term)
            elif row:
                info = cited(row, passages(row)[vector["chunk"]])
            else:
                info = dict(kind="语义相近")
                anchors[item] = vector["chunk"]
            details[item] = dict(item=item, version=hit.version, segment=hit.segment, **info)

        # Reopen raw material only for authorized hits that survived fusion.
        if anchors:
            for doc in documents(view, anchors):
                item = doc["item"]
                details[item]["excerpt"] = doc["chunks"][anchors[item]][:200]
        return list(details.values())


def sync(support, archive):
    with closing(DesktopSearch(support)) as worker:
        worker.archive = archive
        for _ in range(3):
            try:
                view = worker.snapshot()
                worker.maintain(view, wait=True)
                if view.stamp == search_sources.stamp(support, archive):
                    return
            except search_sources.RevisionChanged:
                worker.view = None
        raise search_sources.RevisionChanged("Unable to confirm stable input")


def serve():
    with closing(DesktopSearch(Path.home())) as worker:
        deadline = time.monotonic() + 300
        while time.monotonic() < deadline:
            if not select.select([sys.stdin.buffer], [], [], min(45, max(0, deadline-time.monotonic())))[0]:
                if worker.archive:
                    try:
                        worker.maintain(worker.snapshot())
                    except search_sources.RevisionChanged:
                        worker.view = None
                continue
            line = sys.stdin.buffer.readline()
            if not line:
                break
            try:
                result = worker.call(json.loads(line))
            except Exception as exc:
                result = dict(error=type(exc).__name__)
            print(json.dumps(result, ensure_ascii=False, allow_nan=False), flush=True)
            deadline = time.monotonic() + 300


def stop(*_):
    raise SystemExit(0)


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, stop)
    if sys.argv[1:] == ["--sync"]:
        home = Path.home()
        sync(home / "Library/Application Support/PersonOS", home / ".kristal")
    else:
        serve()
