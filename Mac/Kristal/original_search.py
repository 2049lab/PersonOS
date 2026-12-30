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
from dataclasses import dataclass
from functools import partial
from pathlib import Path
from typing import NamedTuple

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))
if LIB.parent.name == "Mac":
    sys.path.insert(1, str(LIB.parents[1] / "Scripts/session_memory"))

import search_media
import search_sources
import search_wechat
from retrieval import CITATION_LIMIT, ReadingIndex as ReadingCatalog
from local_passages import LiteralMemory, PassageQuery
from search_index import SharedIndex, evidence_key

LOCAL_SOURCES = (search_wechat, search_media)
INITIAL_INDEX_TIMEOUT = 5.5
IMMEDIATE_TIMEOUT = 1.5
PAGE = 20  # Kristal returns at most this many authorized handles per call.
PAGES = 3  # Include the bounded backfill for repeated evidence.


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

    @classmethod
    def parse(cls, data):
        if not isinstance(data, dict) or data.keys() - cls.__annotations__.keys():
            raise ValueError("Unknown retrieval setting")
        options = cls(**data)
        if (type(options.version) is not int or options.version != 1
                or options.mode not in ("auto", "text")
                or options.revision not in ("auto", "current", "history")
                or type(options.topK) is not int or not 0 <= options.topK <= PAGE
                or any(type(v) is not bool for v in (options.rerank, options.deduplicate, options.readings))):
            raise ValueError("Invalid retrieval setting")
        return options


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
    if not span:
        return 0
    if query.question:
        state = _state(title, excerpt_of(text, query.term, span))
        return -state if query.question.history and not query.question.multiple else state
    if _status(query.term):
        return 0
    explicit = _status(title)
    if explicit:
        return explicit
    _, start, end = span
    before = _BOUNDARY.split(text[max(0, start-24):start])[-1]
    after = _BOUNDARY.split(text[end:end+24], maxsplit=1)[0]
    return _status(before + text[start:end] + after)


_PROVISIONAL = re.compile(
    r"暂定|待定|拟定|提议|草拟|设想|备选|征求意见|未生效|已撤销|已经撤销|已撤回|仅供讨论|已失效|"
    r"(?<![模虚草])拟(?=[\u3400-\u9fff])|尚未通过|未获批准|待审核|待核实|有待确认")
_APPROVED = re.compile(r"经批准|已批准|获批|核准|审核通过|审定|批准执行|已生效")
_ARCHIVE = re.compile(r"存档|留档|归档|仅供查阅|仅供参考|历史资料|备查")
_CHANGE = re.compile(r"改[为成到在]|变更为|调整为|更改为|迁[至到]|延[至到]|推迟|提前至|修正为|现行|正式生效")
_FORWARD = re.compile(r"转发|转述|转贴|转寄|转载|转抄|抄录|照抄|摘自|复述|复制自|原话|旧版|备份")
_CLAUSE = re.compile(r"[，。；：！？,;:!?\n]+")


def _state(title, text):
    # A correction may mention that a previous value is invalid. Do not
    # classify that entire record as a draft just because it explains why.
    if _DRAFT.search(title) or _PROVISIONAL.search(title):
        return -1
    if _CHANGE.search(text):
        return 2  # An explicit replacement may supersede an earlier confirmation.
    if _REVISED.search(title):
        return 1
    if _PROVISIONAL.search(text) or _DRAFT.search(text):
        return -1
    return int(bool(_REVISED.search(text) or _APPROVED.search(text)))


class _Candidate(NamedTuple):
    strength: float
    priority: int
    evidence: tuple | None
    detail: dict
    title: str
    channel: str
    at: float
    state: int
    forward: bool
    support: int = 0

    def repeats(self, other):
        if not self.evidence or not other.evidence or len(self.evidence) != 1 or len(other.evidence) != 1:
            return False
        # A lifecycle notice may precede an intact copy of a multi-clause
        # record. Never strip a suffix, which could add a correction or limit.
        source, quoted = other.evidence[0], self.evidence[0]
        if quoted.endswith(source) and len(quoted) > len(source):
            header = quoted[:-len(source)]
            if len(header) <= 48 and _CLAUSE.search(header[-1]) and (
                    _ARCHIVE.search(header) or _FORWARD.search(header)):
                return True
        # The forwarded assertion must end at an actual clause boundary in
        # both sources. A changed number or appended qualification is distinct.
        last = _CLAUSE.split(self.evidence[0].strip(" 。！？；，,;!?"))[-1]
        parts = _CLAUSE.split(other.evidence[0].strip(" 。！？；，,;!?"))
        if other.forward:
            return len(last) >= 8 and last == parts[-1]
        return len(last) >= 8 and any(part.endswith(last) or (last.endswith(part) and len(part) >= 8)
                                      for part in parts)

    @property
    def identity(self):
        return self.evidence or self.detail["item"]

    @property
    def pattern(self):
        """Space out repeated session excerpts without asserting they are copies."""
        if self.detail.get("raw") and self.detail.get("citations"):
            text = re.sub(r"\d+", "#", self.detail["excerpt"].casefold())
            if len(text) >= 12:
                return self.strength, self.state, text
        return self.identity


def _question_results(query, groups, limit, options, trace):
    """Filter competing interpretations before giving complementary sources a slot."""
    q = query.question
    candidates = [max(group, key=lambda c: (c.strength, c.priority, bool(c.detail.get("citations"))))
                  for group in groups.values()]
    # Use only the visible, query-local pool. Repeated phrases provide context
    # without indexing names, learning identities or retaining query histories.
    terms = {c.identity: q.support(c.title, c.detail["excerpt"]) for c in candidates}
    def mark(pool, reason):
        if trace is not None:
            for c in pool:
                trace["pool"][c.detail["item"]]["reason"] = reason

    mark(candidates, "draft")
    if q.current:
        candidates = [c for c in candidates if c.state >= 0]
    mark(candidates, "weak")
    strongest = max((c.strength for c in candidates if 0 < c.strength < 1), default=0)
    pool = [c for c in candidates if not c.strength or c.strength >= strongest * 0.6]
    if not pool:
        return []
    best = max(pool, key=lambda c: (c.strength, c.priority))
    mark(pool, "scope")
    leading = terms[best.identity]
    if leading and not q.cross_scope:
        context = q.context([terms[c.identity] for c in candidates], leading)
        if context:
            pool = [c for c in pool if context <= terms[c.identity] or c.strength >= 1]
            # A common heading on its own does not support a different, long
            # question about that collection. Avoid returning a page of it.
            if len(pool) >= 4 and not q.codes and not q.names and len(q.terms) >= len(context) + 4:
                pool = [c for c in pool if terms[c.identity] != context or c.strength >= 1]
        if q.multiple and not q.history and context and not q.codes:
            # A shared topic alone does not answer either half of a compound question.
            # Keep it unless two different passages supply distinct additional cues.
            common = frozenset.intersection(*(terms[c.identity] for c in pool)) if pool else frozenset()
            topics = {terms[c.identity] - common for c in pool}
            if common and len(topics - {frozenset()}) >= 2:
                pool = [c for c in pool if terms[c.identity] != common or c.strength >= 1]
        if not q.multiple and not q.history:
            # A strict subset often names only the same project, or the same
            # person without the qualifying role. Do not fill the page with it.
            pool = [c for c in pool if not terms[c.identity] < leading
                    or c.strength >= 1]

    mark(pool, "revision")
    if not q.history:
        revisions = [c for c in pool if c.state > 0]
        pool = [c for c in pool if not any(
            c.state < r.state and (c.state < 0 or (q.current and c.at < r.at))
            and terms[c.identity] and terms[c.identity] <= terms[r.identity]
            for r in revisions)]
    elif not q.multiple and any(c.state < 0 for c in pool):
        pool = [c for c in pool if c.state < 0 or c.strength >= 1]

    # Copies with a new preamble have different exact keys. Group only a
    # verified repeated statement, and let its original supply all locators.
    originals = [c for c in pool if not c.forward]
    for c in list(pool):
        if not options.deduplicate or not c.forward:
            continue
        for base in originals:
            if c.repeats(base):
                groups[base.identity].extend(groups[c.identity])
                pool.remove(c)
                break
        else:
            originals.append(c)

    mark(pool, "limit")
    result = []
    covered, channels, states = set(), set(), set()
    while pool and len(result) < limit:
        def rank(c):
            # Add coverage only among supported candidates. Relevance remains
            # primary on single-fact searches and SDK order breaks ties.
            if not options.rerank:
                return (c.strength, c.priority)
            extra = len(terms[c.identity] - covered) if q.multiple and result else 0
            phase = q.history and q.multiple and c.state not in states and c.state != 0
            return (int(phase), c.strength + extra / (1 + len(q.terms)),
                    c.state if q.current else 0, c.priority, c.channel not in channels, not c.forward,
                    tuple(t in terms[c.identity] for t in q.terms) if q.multiple else ())

        selected = max(pool, key=rank)
        pool.remove(selected)
        covered.update(terms[selected.identity])
        channels.add(selected.channel)
        states.add(selected.state)
        result.append(selected)
    return [_with_copies(c, groups[c.identity]) for c in result]


def _with_copies(winner, group):
    if len(group) > 1:
        winner.detail["copies"] = {c.detail["item"]: c.detail["version"] for c in group if c is not winner}
    return winner.detail


def _ranked(groups, options):
    """Within a relevance tier retain the provider's fused (or dated) order."""
    result = []
    for group in groups.values():
        # Prefer a verifiable turn among equally relevant copies. Never borrow
        # the segment, offset or role from a different item.
        winner = max(group, key=lambda c: (c.strength, c.priority, bool(c.detail.get("citations"))))
        _with_copies(winner, group)
        result.append(winner)
    if options.rerank and any(c.support for c in result):
        result.sort(key=lambda c: (c.strength, c.state, c.support, c.priority), reverse=True)
    else:
        result.sort(key=lambda c: (c.strength, c.priority), reverse=True)
    if options.rerank and options.deduplicate:
        # Keep the leading occurrence and fill spare slots in the original
        # order. A different amount or date must retain its own receipt.
        first = {}
        for c in result:
            first.setdefault(c.pattern, c.detail["item"])
        leaders = set(first.values())
        if len(leaders) < len(result):
            result.sort(key=lambda c: (c.strength, c.state, c.detail["item"] in leaders), reverse=True)
    return [c.detail for c in result]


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
                hits = self.find(view, term, allowed, limit, readings=readings, policy=options, trace=trace)
                if not hits and allowed and options.mode != "text" and self.finish_initial_write():
                    hits = self.find(view, term, allowed, limit, readings=readings, policy=options, trace=trace)
                if view.stamp == search_sources.stamp(self.support, self.archive, LOCAL_SOURCES):
                    if trace is not None:
                        trace["ms"] = round((time.perf_counter() - started) * 1000, 2)
                    return dict(hits=hits)
            except search_sources.RevisionChanged:
                self.view = None
        return dict(hits=[])

    def find(self, view, term, allowed, limit, *, readings=True, policy=RetrievalOptions(), trace=None):
        self.shared.prepare(view)
        scope = view.items if allowed is view.items else {
            item: view.items[item] for item in allowed if item in view.items
        }
        query = PassageQuery(term)
        q = query.question
        if q and policy.revision != "auto":
            q.current = policy.revision == "current"
            q.history = policy.revision == "history"
        use_vectors = policy.mode != "text" and not self.warming and self.shared.embedder.installed
        if trace is not None:
            trace.clear()
            trace.update(visible=len(scope), limit=limit, pool={}, probes=[], readings=readings,
                         vectors=use_vectors, isQuestion=bool(q), terms=list(q.terms) if q else list(query.words),
                         multiple=bool(q and q.multiple), current=bool(q and q.current), history=bool(q and q.history))
        if not scope:
            return []
        memory = self.shared.memory
        literal = isinstance(memory, LiteralMemory)
        rank = None
        if policy.rerank and not q and self.shared.has_discussions(scope):
            rank = partial(self.shared.keyword_priority, query)
        groups = {}
        seen = set()
        # The in-process reader can retain the same bounded backfill in one
        # pass. Avoid rescanning the full catalog for each page of copies.
        batch = PAGE * PAGES if literal and rank else PAGE

        def collect(probe, *, vectors=False, supplement=False, originals=False):
            options = dict(query=query, rank=rank, recent=PAGE if rank else 0) if literal else {}
            if originals and rank:
                remaining = self.shared.discussions(scope, seen)
            else:
                remaining = {k: v for k, v in scope.items() if k not in seen} if seen else scope
            if not remaining:
                return 0
            started = time.perf_counter()
            if originals:
                hits = self.shared.raw_matches(query, remaining, PAGE, rank)
            else:
                hits = memory.context(probe, allowed=remaining, executor=self.pool, limit=batch,
                                      readings=readings, vectors=vectors, **options)
            origin = "question" if originals and q else "supplement" if supplement else "hybrid" if vectors else "text"
            if trace is not None:
                trace["probes"].append(dict(origin=origin, count=len(hits),
                                            ms=round((time.perf_counter() - started) * 1000, 2)))
            for hit in hits:
                item = hit.item
                if (item not in remaining or item in seen or not hit.segment
                        or hit.version != view.metadata[item]["version"] or not (hit.raw or readings)):
                    continue
                candidate = self._candidate(view, query, hit, rerank=policy.rerank)
                if not candidate or (originals and rank and not candidate.support):
                    continue
                if trace is not None:
                    trace["pool"][item] = dict(strength=candidate.strength, priority=candidate.priority,
                                               state=candidate.state, origin=origin, reason="weak",
                                               excerpt=candidate.detail["excerpt"])
                # A shorter probe must prove the complete query in the same passage.
                # Reject loose character overlap, but keep genuine semantic hits.
                if not candidate.strength:
                    if supplement or (query.question and query.question.codes):
                        continue
                    if (query.near or query.question) and not hit.vector:
                        continue
                seen.add(item)
                if not policy.deduplicate:
                    candidate = candidate._replace(evidence=None)
                if trace is not None:
                    trace["pool"][item]["reason"] = "copy"
                groups.setdefault(candidate.identity, []).append(candidate)
            return len(hits)

        count = collect(term, vectors=use_vectors)
        diversify = policy.rerank and policy.deduplicate and not q
        if not literal and rank and count == PAGE:
            # Only supplement a full hybrid page short on discussions. No
            # extra embedding, SDK read or scan of media and message windows.
            supported = sum(bool(group[0].support) for group in groups.values())
            if supported < max(limit, PAGE // 2):
                collect(term, originals=True, supplement=True)
        for _ in range(1, PAGES):
            if batch > PAGE or count < PAGE or len(seen) == len(scope):
                break
            distinct = len({g[0].pattern for g in groups.values()}) if diversify else len(groups)
            if distinct >= limit:
                break
            count = collect(term)
        if not literal and query.question:
            collect(term, originals=True, supplement=True)
        elif not literal and query.near and len(groups) < limit:
            # TiMem stops at exact matches. Ask its authorized text ledger for
            # adjacent words too, without encoding a second query.
            collect(term[:2] if len(term) >= 4 else term[:1], supplement=True)
        if query.question and groups:
            selected = _question_results(query, groups, limit, policy, trace)
        else:
            ranked = _ranked(groups, policy)
            selected = ranked[:limit]
            if trace is not None:
                for hit in ranked:
                    trace["pool"][hit["item"]]["reason"] = "limit"
        if trace is not None:
            for position, hit in enumerate(selected, 1):
                trace["pool"][hit["item"]].update(rank=position, reason="returned")
                for item in hit.get("copies", {}):
                    trace["pool"][item].update(reason="copy", representative=hit["item"])
        # Local matches are lookup hints. Swift verifies the original before displaying an excerpt.
        for hit in selected:
            if "source" in hit:
                hit.pop("excerpt", None)
        return selected

    def _candidate(self, view, query, hit, *, rerank=True):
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
        supporting = []
        if hit.part is None:
            # A vector coordinate belongs to one specific view and window.
            if hit.raw:
                index = hit.vector["chunk"]
        elif original:
            # An item can match its heading, summary and multiple turns. Return
            # the strongest actual passage, keeping the same authorized handle.
            best = (span[0] if span else 0, 0, 0, 0, 0, 0)
            prior = getattr(hit, "locations", None) if hit.raw else None
            chunks = original.lexical()["chunks"]
            for i in prior if prior else range(len(chunks)):
                text = chunks[i]
                found = prior[i] if prior else query.locate(text, title)
                if not found:
                    continue
                located = original.locators[i] is not None
                if match and not located:
                    continue  # Don't lose a reading's citations to a bare title or annotation.
                revision = _revision(query, title, text, found)
                if query.question:
                    if query.question.current and revision < 0:
                        continue
                    if located and query.question.multiple:
                        supporting.append((found[0], i))
                # Windows follow native turn order. A later explicit correction
                # supersedes a confirmation, while a later draft does not.
                if query.question and query.question.history and not query.question.multiple:
                    tie = -i
                else:
                    tie = i if located and revision > 0 else int(hit.raw and i == hit.part)
                context = 0
                if not query.question and isinstance(original.locators[i], dict):
                    supporting.append((found[0], i))
                    if rerank and not revision:
                        # Prefer a match with surrounding evidence over a bare echo.
                        context = min(120, len(text) - (found[2] - found[1]))
                rank = (found[0], int(i >= original.title_count), revision, int(located), context, tie)
                if rank > best:
                    index, span, best = i, found, rank
            if index is None and hit.raw:
                index = hit.part
        support = 0
        if index is not None and item in getattr(view, "local", {}):
            doc = view.local[item]
            source = self.shared.source_match(doc, hit, index)
            text = original.header + original.row["chunks"][index]
            span = span or query.locate(text, title)
            info = dict(kind=doc["kind"], source=source, raw=True, excerpt=excerpt_of(text, query.term, span))
            # Local receipts must keep their own identity, even when a message quotes an archive item.
            key = None
        elif index is not None:
            # For comparisons an earlier matching turn can be the missing half.
            # Keep the authorized body order, never reuse reading part numbers.
            turns = None
            if query.question:
                turns = [i for score, i in supporting if span and score >= span[0] * 0.6]
            elif supporting and span:
                turns = [i for score, i in supporting if score == span[0]]
                support = original.support(turns)
            text, citations = self.shared.raw_match(hit, index, query=query, turns=turns)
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
        if span and info.get("raw") and "source" not in info and span[2] - span[1] <= 256:
            detail["focus"] = text[span[1]:span[2]]
        strength = span[0] if span else 0
        title_weight = 0
        if strength and title_match:
            title_weight = 1 + int(title.casefold() == query.term.casefold())
        channel = view.metadata[item].get("channel", "")
        at = original.row["at"].timestamp() if original else 0
        revision = _revision(query, title, text, span)
        state = _state(title, info["excerpt"]) if query.question else revision
        forwarded = bool(query.question and (_FORWARD.search(title) or _FORWARD.search(text[:12])
                                             or _ARCHIVE.search(title) or _ARCHIVE.search(text[:12])))
        return _Candidate(strength, title_weight + revision, key, detail, title, channel, at, state, forwarded, support)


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
