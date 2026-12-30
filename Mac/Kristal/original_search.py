"""One authorized Kristal context for desktop and Agent. See docs/shared-retrieval.md."""
from __future__ import annotations

import json
import os
import re
import select
import signal
import sqlite3
import sys
import time
from concurrent.futures import ThreadPoolExecutor, wait as wait_for
from contextlib import closing
from pathlib import Path

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))
if LIB.parent.name == "Mac":
    sys.path.insert(1, str(LIB.parents[1] / "Scripts/session_memory"))

import search_sources
import search_wechat
import search_media
from retrieval import CITATION_LIMIT, ReadingIndex as ReadingCatalog
from search_index import SharedIndex, passages

LOCAL_SOURCES = (search_wechat, search_media)
INITIAL_INDEX_TIMEOUT = 5.5
IMMEDIATE_TIMEOUT = 1.5
IDLE_LEASE_SECONDS = 10
MAX_SYNC_PASSES = 3


def excerpt_of(excerpt, term):
    if term and len(excerpt) > 240:
        # Keep a literal identifier in view even deep in an older, long quotation.
        found = re.search(re.escape(term), excerpt, re.IGNORECASE)
        if found:
            width = max(240, len(term))
            start = max(0, min(found.start() - (width - len(term)) // 2, len(excerpt) - width))
            excerpt = excerpt[start:start + width]
        else:
            excerpt = excerpt[:240]
    return excerpt


def cited(row, match, term=None):
    citations = [row["citations"][key] for key in match["refs"][:CITATION_LIMIT]]
    if not citations:
        raise ValueError("Missing reading source")
    return dict(kind=match["kind"], excerpt=excerpt_of(match["text"], term), citations=citations)


class InteractiveRequest(Exception):
    """An interactive reader needs the leased directory at the next batch boundary."""


def _scope(view, request):
    """Reuse the full inventory only when every source and original version is covered."""
    local = getattr(view, "local", {})
    groups = getattr(view, "by_kind", {})
    sources = set(request.get("sources", ()))
    allowed = {k for k, v in request["allowed"].items()
               if k in view.metadata and view.metadata[k]["version"] == v and k not in local}
    if not request["excluded"] and len(allowed) + len(local) == len(view.items) and groups.keys() <= sources:
        return view.items
    for kind in sources:
        allowed.update(groups.get(kind, ()))
    allowed.difference_update(request["excluded"])
    return allowed


class DesktopSearch:
    """Keep queries scoped and independent of the asynchronous initial backfill."""

    def __init__(self, support, embedder=None):
        self.support = support
        self.shared = SharedIndex(support, embedder, catalog=ReadingCatalog())
        self.pool = ThreadPoolExecutor(3, thread_name_prefix="retrieval")
        self.preparation = self.encoder_start = self.cache_load = None
        self.pending = self.view = None
        self.warming = False
        self.initial_deadline = 0.0
        self.stories = None
        self.archive = None
        self.stopping = False

    def close(self):
        self.stopping = True
        self.pool.shutdown(wait=True)
        try:
            if self.stories is not None:
                self.stories.close()
        finally:
            self.shared.close()

    def snapshot(self):
        if self.view is None or self.view.stamp != search_sources.stamp(self.support, self.archive, LOCAL_SOURCES):
            self.view = search_sources.snapshot(self.support, self.archive, LOCAL_SOURCES, self.view)
        return self.view

    def connect(self, *, wait):
        try:
            return self.shared.acquire()
        except PermissionError:
            raise
        except (OSError, RuntimeError, ValueError, sqlite3.Error):
            if wait:
                raise
            return False

    def _load_cache(self):
        try:
            return self.shared.memory.warm()
        except (OSError, ValueError, sqlite3.Error):
            return False

    def _first_snapshot(self):
        # Opening the leased SQLite directory and reading the authorized
        # archive use distinct databases. Do not serialize those two reads.
        connection = self.pool.submit(self.connect, wait=False)
        try:
            view = self.snapshot()
        finally:
            connected = connection.result()
        return view, connected

    def _prepare_reader(self):
        view, connected = self._first_snapshot()
        if self.stopping or not view.items:
            return False
        if connected and self.shared.embedder.installed:
            self.encoder_start = self.pool.submit(self.shared.embedder.warm)
            self.cache_load = self.pool.submit(self._load_cache)
        self.shared.prepare(view)
        return view.stamp == search_sources.stamp(self.support, self.archive, LOCAL_SOURCES)

    def _prepared(self):
        if self.preparation is None:
            return False
        try:
            return self.preparation.result()
        except (search_sources.RevisionChanged, OSError, ValueError, sqlite3.Error):
            # Never rely on an incomplete snapshot. The request path retries
            # against the current grant, archive version and vector lease.
            self.view = None
            return False
        finally:
            self.preparation = None

    def wait_warm(self):
        """Wait for explicit preparation. Interactive reads only join the source loader."""
        prepared = self._prepared() if self.preparation is not None else self.shared.prepared
        for pending in (self.encoder_start, self.cache_load):
            if pending is not None:
                pending.result()
        return prepared

    def idle(self):
        if self.preparation is not None:
            if not self.preparation.done():
                return
            self._prepared()
        if any(job and not job.done() for job in (self.pending, self.encoder_start, self.cache_load)):
            return
        if self.pending:
            try:
                self.finish_pending()
            except search_sources.RevisionChanged:
                self.view = None
        self.shared.release_idle()
        self.encoder_start = self.cache_load = None
        self.initial_deadline = 0.0

    def publication(self, view, *, scheduled=False):
        """A separate snapshot per writer keeps foreground preparation independent."""
        latest = view

        def current(staged):
            nonlocal latest
            if self.stopping:
                return False
            if scheduled and self.shared.requested():
                raise InteractiveRequest()
            if not staged:
                return view.original_stamp == search_sources.stamp(
                    self.support, self.archive, LOCAL_SOURCES, readings=False)
            if latest.stamp != search_sources.stamp(self.support, self.archive, LOCAL_SOURCES):
                latest = search_sources.snapshot(self.support, self.archive, LOCAL_SOURCES, latest)
            if latest is view:
                return True
            # Include changes to the grant itself, even if the same IDs remain
            # visible. A completed reading elsewhere need not restart this batch.
            return (view.original_stamp == latest.original_stamp
                    and all(view.items[k] == latest.items.get(k) for k in staged))

        return current

    def finish_pending(self):
        try:
            self.pending.result()
        finally:
            self.pending = None
            self.warming = False

    def maintain(self, view, *, wait=False, connected=None):
        if connected is None:
            connected = self.connect(wait=wait)
        self.shared.prepare(view)
        if self.shared.waiting:
            # The scheduled writer may have yielded while text was being prepared.
            connected = self.connect(wait=wait)
        if self.pending:
            if not self.pending.done() and not wait:
                return
            self.finish_pending()
        if not connected or not self.shared.needs_sync(view):
            return

        current = self.publication(view)
        if not self.shared.embedder.installed:
            self.shared.prune(view, reconcile=current)
            return
        changed = self.shared.changes(view)
        # Refreshing a single long session can require tens of model calls. Let searches
        # use other current records while it is being updated. Keep new notes read-after-write.
        initial = not self.shared.ready
        immediate = len(changed) <= 8 and self.shared.small_update(changed) and (
            initial or all(view.metadata[i].get("channel") == "manual" for i in changed)
        )
        self.initial_deadline = time.monotonic() + INITIAL_INDEX_TIMEOUT if initial and immediate else 0.0
        self.pending = self.pool.submit(
            self.shared.sync_vectors, view, best_effort=not wait, reconcile=current)
        if wait:
            self.finish_pending()
        elif immediate:
            if wait_for([self.pending], timeout=IMMEDIATE_TIMEOUT).done:
                self.finish_pending()
            else:
                # Text stays available while the same writer finishes.
                self.warming = True

    def finish_initial_write(self):
        # An empty text result can still have a semantic match. Share one deadline
        # across successive keystrokes and never restart a timed-out write.
        remaining = self.initial_deadline - time.monotonic()
        if not self.warming or remaining <= 0 or self.stopping:
            return False
        if not wait_for([self.pending], timeout=remaining).done:
            return False
        self.finish_pending()
        return True

    def call(self, request):
        archive = Path(request["archive"])
        if self.archive is not None and self.archive != archive:
            raise ValueError("Cannot switch archive within a search session")
        self.archive = archive
        if request.get("warm") is True:
            if self.preparation is None and not self.shared.prepared and not self.stopping:
                self.preparation = self.pool.submit(self._prepare_reader)
            pending = (self.preparation, self.encoder_start, self.cache_load)
            if any(job and not job.done() for job in pending):
                return dict(ready=False)
            return dict(ready=self.wait_warm())
        if request.get("story") is not None:
            if self.stories is None:
                from stories import StoryReader
                self.stories = StoryReader(self.support, self.shared.embedder)
            return self.stories.call(request["story"], archive, Path(request["media"]))
        term = request["term"].strip()
        limit = min(20, request["limit"])
        if not term or len(term) > 256 or limit < 1 or term.startswith(("#", "＃")):
            return dict(hits=[])
        self._prepared()
        for _ in range(2):
            try:
                if self.view is None and not self.shared.memory.connected:
                    view, connected = self._first_snapshot()
                    self.maintain(view, connected=connected)
                else:
                    view = self.snapshot()
                    self.maintain(view)
                allowed = _scope(view, request)
                hits = self.find(view, term, allowed, limit, readings=request["readings"])
                if not hits and allowed and self.finish_initial_write():
                    hits = self.find(view, term, allowed, limit, readings=request["readings"])
                if view.stamp == search_sources.stamp(self.support, self.archive, LOCAL_SOURCES):
                    return dict(hits=hits)
            except search_sources.RevisionChanged:
                self.view = None
        return dict(hits=[])

    def find(self, view, term, allowed, limit, *, readings=True):
        self.shared.prepare(view)
        scope = view.items if allowed is view.items else {
            item: view.items[item] for item in allowed if item in view.items
        }
        hits = self.shared.memory.context(term, allowed=scope, executor=self.pool, limit=limit,
                                          readings=readings, vectors=not self.warming and self.shared.embedder.installed)
        details = {}
        for hit in hits:
            item, vector = hit.item, hit.vector
            if item not in scope or hit.version != view.metadata[item]["version"] or not hit.segment:
                continue
            row = view.readings.get(item)
            if hit.raw and item in getattr(view, "local", {}):
                doc = view.local[item]
                source = self.shared.source_match(doc, hit)
                info = dict(kind=doc["kind"], source=source, raw=True)
            elif hit.raw:
                text, citations = self.shared.raw_match(hit)
                kind = "原文" if hit.part is not None else "语义相近"
                info = dict(kind=kind, raw=True, excerpt=excerpt_of(text, term))
                if citations:
                    info.update(kind="引文", citations=citations)
            elif not readings or not row:
                continue
            elif hit.part is not None:
                info = cited(row, self.shared.catalog.match(hit)["match"], term)
            else:
                info = cited(row, passages(row)[vector["chunk"]])
            details[item] = dict(item=item, version=hit.version, segment=hit.segment, **info)
        return list(details.values())


def sync(support, archive):
    with closing(DesktopSearch(support)) as worker:
        worker.archive = archive
        shared = worker.shared
        if not shared.acquire(scheduled=True):
            if not shared.embedder.installed and not (shared.directory / "index/kristal.db").is_file():
                return "offline"
            return "busy"
        if shared.requested():
            return "yielded"
        for attempt in range(MAX_SYNC_PASSES):
            try:
                view = worker.snapshot()
                if shared.memory.needs_sync(view.items, originals=view.raw_items, readings=set(view.readings)):
                    shared.scheduled(view, reconcile=worker.publication(view, scheduled=True))
                if view.stamp == search_sources.stamp(support, archive, LOCAL_SOURCES):
                    return "current" if shared.embedder.installed else "offline"
                if attempt + 1 == MAX_SYNC_PASSES:
                    # The writer finished its inventory but another L2 arrived
                    # during inference. Withdraw superseded rows before yielding
                    # the remaining delta to the next scheduled invocation.
                    latest = worker.snapshot()
                    if latest.original_stamp == view.original_stamp:
                        shared.prune(latest, reconcile=worker.publication(latest, scheduled=True))
                        return "pending"
            except InteractiveRequest:
                return "yielded"
            except search_sources.RevisionChanged:
                worker.view = None
        raise search_sources.RevisionChanged("Unable to confirm stable input")


def serve():
    with closing(DesktopSearch(Path.home())) as worker:
        deadline = time.monotonic() + 300
        while time.monotonic() < deadline:
            timeout = min(IDLE_LEASE_SECONDS, max(0, deadline - time.monotonic()))
            if not select.select([sys.stdin.buffer], [], [], timeout)[0]:
                try:
                    worker.idle()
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
        # Contention is normal. Let launchd keep its interval and distinguish
        # a deferral from completion without exposing input identities.
        state = sync(home / "Library/Application Support/PersonOS", home / ".kristal")
        print(json.dumps(dict(state=state)))
    else:
        serve()
