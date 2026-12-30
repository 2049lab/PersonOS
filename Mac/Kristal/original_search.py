"""One authorized Kristal context for desktop and Agent. See docs/shared-retrieval.md."""
from __future__ import annotations

import json
import os
import select
import signal
import sqlite3
import sys
import time
from concurrent.futures import ThreadPoolExecutor, wait as wait_for
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))
if LIB.parent.name == "Mac":
    sys.path.insert(1, str(LIB.parents[1] / "Scripts/session_memory"))

import search_media
import search_sources
import search_wechat
from retrieval import CITATION_LIMIT, ReadingIndex as ReadingCatalog
from timem.evidence import EvidencePolicy
from timem.retrieval import RetrievalPipeline
from timem.passage_query import excerpt_of
from search_index import SharedIndex

LOCAL_SOURCES = (search_wechat, search_media)
INITIAL_INDEX_TIMEOUT = 5.5
IMMEDIATE_TIMEOUT = 1.5
PAGE = 20  # Kristal returns at most this many authorized handles per call.


@dataclass(frozen=True)
class RetrievalOptions:
    """Optional, versioned subset of retrieval controls. Never accepts access or path fields."""
    version: int = 1
    mode: str = "auto"
    revision: str = "auto"
    topK: int = 0
    rerank: bool = True
    deduplicate: bool = True
    readings: bool = True
    contextType: str = "auto"
    intent: str = "auto"
    maxChars: int = 0
    ranking: str = "default"

    def pipeline(self) -> RetrievalPipeline:
        return RetrievalPipeline.from_config(dict(recall="text" if self.mode == "text" else "hybrid",
                                                  ranking=self.ranking))

    def evidence(self, request: dict) -> EvidencePolicy:
        def resolve(field, fallback):
            value = request.get(field, "auto")
            return fallback if value == "auto" else value

        budget = request.get("max_chars", 4000)
        if type(budget) is not int or not 256 <= budget <= 16000:
            raise ValueError("Invalid request budget")
        return EvidencePolicy(context_type=resolve("context_type", self.contextType),
                              intent=resolve("intent", self.intent),
                              max_chars=min(budget, self.maxChars or budget),
                              revision=self.revision, rerank=self.rerank, deduplicate=self.deduplicate)

    @classmethod
    def parse(cls, data):
        if not isinstance(data, dict) or data.keys() - cls.__annotations__.keys():
            raise ValueError("Unknown retrieval setting")
        options = cls(**data)
        if (type(options.version) is not int or options.version != 1
                or options.mode not in ("auto", "text")
                or options.revision not in ("auto", "current", "history")
                or type(options.maxChars) is not int
                or (options.maxChars != 0 and not 256 <= options.maxChars <= 16000)
                or type(options.contextType) is not str or type(options.intent) is not str
                or type(options.topK) is not int or not 0 <= options.topK <= PAGE
                or any(type(v) is not bool for v in (options.rerank, options.deduplicate, options.readings))):
            raise ValueError("Invalid retrieval setting")
        options.pipeline()
        options.evidence({})
        return options


def cited(row, match, term=None, span=None):
    citations = [row["citations"][key] for key in match["refs"][:CITATION_LIMIT]]
    if not citations:
        raise ValueError("Missing reading source")
    return dict(kind=match["kind"], excerpt=excerpt_of(match["text"], term, span), citations=citations)


class InteractiveRequest(Exception):
    """An interactive reader needs the leased directory at the next batch boundary."""


def _scope(view, request):
    """Reuse the full inventory only when every source and original version is covered."""
    local = getattr(view, "local", {})
    groups = getattr(view, "by_kind", {})
    requested = request.get("sources")
    sources = {k for k in requested if isinstance(k, str)} if isinstance(requested, list) else set()
    allowed = {k for k, v in request["allowed"].items()
               if k in view.metadata and view.metadata[k]["version"] == v and k not in local}
    source = request.get("source")
    if "source" in request and (not isinstance(source, str) or source not in search_sources.SOURCES):
        raise ValueError("Unknown source")
    if not source and not request["excluded"] and len(allowed) + len(local) == len(view.items) and groups.keys() <= sources:
        return view.items
    for kind in sources:
        allowed.update(groups.get(kind, ()))
    allowed.difference_update(request["excluded"])
    if source:
        allowed = {k for k in allowed if search_sources.matches_source(view.metadata[k], source)}
    return allowed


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
        if not connected or not self.shared.needs_sync(view):
            return

        def current():
            return not self.stopping and view.stamp == search_sources.stamp(self.support, self.archive, LOCAL_SOURCES)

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

    def call(self, request, *, trace=None):
        # Internal, opt-in observer for an isolated synthetic lab only. Neither
        # the worker JSON API nor an Agent request can ask for discarded rows.
        started = time.perf_counter()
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
        options = RetrievalOptions.parse(request.get("retrieval", {}))
        evidence = options.evidence(request)
        limit = min(options.topK or PAGE, request["limit"])
        readings = request["readings"] and options.readings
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
                hits = self.find(view, term, allowed, limit, readings=readings, policy=options, trace=trace, evidence=evidence)
                if not hits and allowed and options.mode != "text" and self.finish_initial_write():
                    hits = self.find(view, term, allowed, limit, readings=readings, policy=options, trace=trace, evidence=evidence)
                if view.stamp == search_sources.stamp(self.support, self.archive, LOCAL_SOURCES):
                    break
                raise search_sources.InputsChanging("Search inputs changed")
            except search_sources.InputsChanging:
                # The full projection may be continuously rebuilding.
                self.view = None
                hits = self._retry_originals(request, term, limit, options, evidence, trace)
                break
            except search_sources.RevisionChanged:
                self.view = None
        else:
            hits = []
        if trace is not None:
            trace["ms"] = round((time.perf_counter() - started) * 1000, 2)
        return dict(hits=hits)

    def _retry_originals(self, request, term, limit, options, evidence, trace):
        """Reopen a fresh, independently verified scope without maintaining the durable index."""
        sources = LOCAL_SOURCES if request.get("sources") else ()
        try:
            raw = search_sources.snapshot(self.support, self.archive, sources, readings=False)
            hits = self.find(raw, term, _scope(raw, request), limit, readings=False, policy=options,
                             trace=trace, evidence=evidence)
            if raw.stamp == search_sources.stamp(self.support, self.archive, sources, readings=False):
                return hits
        except search_sources.RevisionChanged:
            return []
        return []

    def find(self, view, term, allowed, limit, *, readings=True, policy=RetrievalOptions(), trace=None, evidence=None):
        self.shared.prepare(view)
        scope = view.items if allowed is view.items else {
            item: view.items[item] for item in allowed if item in view.items
        }
        evidence = evidence or policy.evidence({})
        vectors = policy.mode != "text" and not self.warming and self.shared.embedder.installed
        if trace is not None:
            trace.clear()
        if not scope:
            if trace is not None:
                trace.update(visible=0, pool={}, probes=[], limit=limit, readings=readings, vectors=vectors)
            return []
        hits = self.shared.memory.context(term, allowed=scope, executor=self.pool, limit=limit,
                                          readings=readings, vectors=vectors, policy=evidence,
                                          pipeline=policy.pipeline(), trace=trace)
        if trace is not None:
            trace.update(visible=len(scope), readings=readings, vectors=vectors,
                         contextType=trace.get("context_type", evidence.context_type),
                         intent=trace.get("intent", evidence.intent), maxChars=evidence.max_chars)
        verified = []
        for hit in hits:
            if (hit.item not in scope or not hit.segment or hit.version != view.metadata[hit.item]["version"]
                    or not (hit.raw or readings)):
                continue
            detail = self._resolve(view, hit, term)
            if copies := {k: view.metadata[k]["version"] for k in hit.copies if k in scope}:
                detail["copies"] = copies
            verified.append(detail)
        return verified

    def _resolve(self, view, hit, term):
        """Reopen exactly the view and range selected by TiMem in this snapshot."""
        item = hit.item
        detail = dict(item=item, version=hit.version, segment=hit.segment)
        span = (0, *hit.span) if hit.span else None
        if not hit.raw:
            row = view.readings[item]
            match = self.catalog.match(hit)["match"]
            if hit.ranges:
                index, start, end = hit.ranges[0]
                expected = hit.part if hit.part is not None else hit.vector["chunk"]
                if index != expected or not 0 <= start < end <= len(match["text"]):
                    raise search_sources.RevisionChanged("Invalid reading range")
                match = dict(match, text=match["text"][start:end])
                if hit.span:
                    span = (0, hit.span[0] - start, hit.span[1] - start)
            detail.update(cited(row, match, term, span))
            return detail
        index = hit.part if hit.part is not None else hit.vector["chunk"]
        if item in getattr(view, "local", {}):
            doc = view.local[item]
            return dict(detail, kind=doc["kind"], source=self.shared.source_match(doc, hit, index), raw=True)
        text, citations = self.shared.raw_match(hit, index)
        start, end = hit.ranges[0][1:] if hit.ranges else (0, len(text))
        if hit.span:
            first, last = hit.span
            span = (0, first - start, last - start)
            if start <= first < last <= end and last - first <= 256:
                detail["focus"] = text[first:last]
        detail.update(kind="原文" if hit.part is not None else "语义相近", raw=True,
                      excerpt=excerpt_of(text[start:end], term, span))
        if citations:
            detail.update(kind="引文", citations=citations)
        return detail


def sync(support, archive) -> bool | None:
    """True after verification, False on sustained churn, None when yielding the lock."""
    with closing(DesktopSearch(support)) as worker:
        worker.archive = archive
        shared = worker.shared
        if not shared.acquire(scheduled=True) or shared.requested():
            return
        attempts = 3
        for attempt in range(attempts):
            try:
                view = worker.snapshot()
                if shared.memory.needs_sync(view.items, originals=view.raw_items, readings=set(view.readings)):
                    def current():
                        if shared.requested():
                            raise InteractiveRequest()
                        return view.stamp == search_sources.stamp(support, archive, LOCAL_SOURCES)

                    shared.scheduled(view, reconcile=current)
                if view.stamp == search_sources.stamp(support, archive, LOCAL_SOURCES):
                    return True
            except InteractiveRequest:
                return
            except search_sources.InputsChanging:
                # snapshot() rechecks permissions and can reuse unchanged local sources.
                continue
            except search_sources.RevisionChanged:
                if attempt + 1 == attempts:
                    raise
                worker.view = None
        return False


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
        if sync(home / "Library/Application Support/PersonOS", home / ".kristal") is False:
            print("Index refresh deferred. Sources changed during sync. Retrying on the next run.", file=sys.stderr)
    else:
        serve()
