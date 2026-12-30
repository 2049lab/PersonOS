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
from retrieval import CITATION_LIMIT, ReadingIndex as ReadingCatalog
from local_passages import LiteralMemory, PassageQuery
from search_index import SharedIndex, evidence_key

INITIAL_INDEX_TIMEOUT = 5.5
IMMEDIATE_TIMEOUT = 1.5


def excerpt_of(excerpt, term, span=None):
    if term and len(excerpt) > 240:
        span = span or PassageQuery(term).locate(excerpt)
        # Keep a literal identifier in view even deep in an older, long quotation.
        if span:
            _, first, last = span
            size = min(last - first, 256)
            width = max(240, size)
            start = max(0, min(first - (width - size) // 2, len(excerpt) - width))
            excerpt = excerpt[start:start + width]
        else:
            excerpt = excerpt[:240]
    return excerpt


def cited(row, match, term=None, span=None):
    citations = [row["citations"][key] for key in match["refs"][:CITATION_LIMIT]]
    if not citations:
        raise ValueError("Missing reading source")
    return dict(kind=match["kind"], excerpt=excerpt_of(match["text"], term, span), citations=citations)


# Explicit status is a tie-breaker among matching passages. A reimport time
# or an item-local version number alone says nothing about another source.
_DRAFT = re.compile(r"草稿|初稿|草案|旧版|待确认|未定稿|作废|已废弃|\b(?:draft|obsolete|superseded)\b", re.I)
_REVISED = re.compile(r"定稿|终稿|修订|更正|最终版|正式版|已确认|\b(?:final|revised|approved)\b", re.I)
_BOUNDARY = re.compile(r"[。！？；\n]")


def _status(text):
    if _DRAFT.search(text):
        return -1
    return int(bool(_REVISED.search(text)))


def _revision(query, title, text, span):
    if not span or _status(query.term):
        return 0
    explicit = _status(title)
    if explicit:
        return explicit
    _, start, end = span
    before = _BOUNDARY.split(text[max(0, start-24):start])[-1]
    after = _BOUNDARY.split(text[end:end+24], maxsplit=1)[0]
    return _status(before + text[start:end] + after)


def _ranked(candidates):
    """Within a relevance tier retain the provider's fused (or dated) order."""
    groups = {}
    for score, key, detail in sorted(candidates, key=lambda row: row[0], reverse=True):
        groups.setdefault(key or detail["item"], []).append((score, detail))

    result = []
    for group in groups.values():
        # Prefer a verifiable turn among equally relevant copies. Never borrow
        # the segment, offset or role from a different item.
        _, winner = max(group, key=lambda pair: (pair[0], bool(pair[1].get("citations"))))
        if len(group) > 1:
            winner["copies"] = {d["item"]: d["version"] for _, d in group if d is not winner}
        result.append(winner)
    return result


class InteractiveRequest(Exception):
    """An interactive reader needs the leased directory at the next batch boundary."""


class DesktopSearch:
    """Keep queries scoped and independent of the asynchronous initial backfill."""

    def __init__(self, support, embedder=None):
        self.support = support
        self.catalog = ReadingCatalog()
        self.shared = SharedIndex(support, embedder, catalog=self.catalog)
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
        if self.view is None or self.view.stamp != search_sources.stamp(self.support, self.archive):
            self.view = search_sources.snapshot(self.support, self.archive)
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
        return view.stamp == search_sources.stamp(self.support, self.archive)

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
        prepared = self._prepared() if self.preparation is not None else self.view is not None
        for pending in (self.encoder_start, self.cache_load):
            if pending is not None:
                pending.result()
        return prepared

    def idle(self):
        if self.preparation is not None:
            if not self.preparation.done():
                return
            self._prepared()
        if self.view is not None:
            self.maintain(self.snapshot())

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
        if not connected or not self.shared.memory.needs_sync(view.items):
            return

        def current():
            return not self.stopping and view.stamp == search_sources.stamp(self.support, self.archive)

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
            if self.preparation is None and self.view is None and not self.stopping:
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
                allowed = {k for k, v in request["allowed"].items()
                           if k in view.metadata and view.metadata[k]["version"] == v}
                allowed.difference_update(request["excluded"])
                hits = self.find(view, term, allowed, limit, readings=request["readings"])
                if not hits and allowed and self.finish_initial_write():
                    hits = self.find(view, term, allowed, limit, readings=request["readings"])
                if view.stamp == search_sources.stamp(self.support, self.archive):
                    return dict(hits=hits)
            except search_sources.RevisionChanged:
                self.view = None
        return dict(hits=[])

    def find(self, view, term, allowed, limit, *, readings=True):
        self.shared.prepare(view)
        scope = {item: view.items[item] for item in allowed if item in view.items}
        if not scope:
            return []
        query = PassageQuery(term)
        memory = self.shared.memory
        literal = isinstance(memory, LiteralMemory)
        candidates = []
        seen = set()

        def collect(probe, *, vectors=False, supplement=False):
            options = {"query": query} if literal else {}
            hits = memory.context(probe, allowed=scope, executor=self.pool, limit=20,
                                  readings=readings, vectors=vectors, **options)
            for hit in hits:
                item = hit.item
                if (item not in scope or item in seen or not hit.segment
                        or hit.version != view.metadata[item]["version"] or not (hit.raw or readings)):
                    continue
                candidate = self._candidate(view, query, hit)
                if not candidate:
                    continue
                # A shorter probe must prove the complete query in the same passage.
                # Reject loose character overlap, but keep genuine semantic hits.
                if not candidate[0][0] and (supplement or (query.near and not hit.vector)):
                    continue
                seen.add(item)
                candidates.append(candidate)

        collect(term, vectors=not self.warming and self.shared.embedder.installed)
        if not literal and query.near and len(seen) < limit:
            # TiMem stops at exact matches. Ask its authorized text ledger for
            # adjacent words too, without encoding or caching a second query.
            collect(term[:2] if len(term) >= 4 else term[:1], supplement=True)
        return _ranked(candidates)[:limit]

    def _candidate(self, view, query, hit):
        item = hit.item
        original = self.shared.original(hit)
        title = original.title if original else ""
        title_match = query.locate(title)
        match = span = None
        row = view.readings.get(item)
        if not hit.raw:
            if not row:
                return None
            match = self.catalog.match(hit)["match"]
            span = query.locate(match["text"])
        index = None
        if hit.part is None:
            # A vector coordinate belongs to one specific view and window.
            if hit.raw:
                index = hit.vector["chunk"]
        elif original:
            # An item can match its heading, summary and multiple turns. Return
            # the strongest actual passage, keeping the same authorized handle.
            best = (span[0] if span else 0, 0, 0, 0)
            for i, text in enumerate(original.row["chunks"]):
                found = query.locate(text)
                if not found:
                    continue
                body = i >= original.title_count
                rank = (found[0], int(body), _revision(query, title, text, found),
                        int(bool(original.locators[i])))
                if rank > best:
                    index, span, best = i, found, rank
            if index is None and hit.raw:
                index = hit.part
        if index is not None:
            text, citations = self.shared.raw_match(hit, index, query=query)
            if not span:
                span = query.locate(text)
            kind = "原文" if hit.part is not None else "语义相近"
            info = dict(kind=kind, raw=True, excerpt=excerpt_of(text, query.term, span))
            if citations:
                info.update(kind="引文", citations=citations)
            key = original.evidence(index)
        elif match:
            text = match["text"]
            info = cited(row, match, query.term, span)
            key = evidence_key([text]) if match["kind"] == "引文" else None
        else:
            return None
        detail = dict(item=item, version=hit.version, segment=hit.segment, **info)
        if span and info.get("raw") and span[2] - span[1] <= 256:
            detail["focus"] = text[span[1]:span[2]]
        strength = span[0] if span else 0
        title_weight = int(bool(title_match)) + int(title.casefold() == query.term.casefold()) if strength else 0
        rank = (strength, title_weight + _revision(query, title, text, span))
        return rank, key, detail


def sync(support, archive):
    with closing(DesktopSearch(support)) as worker:
        worker.archive = archive
        shared = worker.shared
        if not shared.acquire(scheduled=True) or shared.requested():
            return
        for _ in range(3):
            try:
                view = worker.snapshot()
                if shared.memory.needs_sync(view.items, originals=view.raw_items, readings=set(view.readings)):
                    def current():
                        if shared.requested():
                            raise InteractiveRequest()
                        return view.stamp == search_sources.stamp(support, archive)

                    shared.scheduled(view, reconcile=current)
                if view.stamp == search_sources.stamp(support, archive):
                    return
            except InteractiveRequest:
                return
            except search_sources.RevisionChanged:
                worker.view = None
        raise search_sources.RevisionChanged("Unable to confirm stable input")


def serve():
    with closing(DesktopSearch(Path.home())) as worker:
        deadline = time.monotonic() + 300
        while time.monotonic() < deadline:
            if not select.select([sys.stdin.buffer], [], [], min(45, max(0, deadline-time.monotonic())))[0]:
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
        sync(home / "Library/Application Support/PersonOS", home / ".kristal")
    else:
        serve()
