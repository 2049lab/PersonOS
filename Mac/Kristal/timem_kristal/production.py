"""Project shared TiMem stories into Kristal's versioned, permissioned records."""

from __future__ import annotations

from collections import defaultdict
from datetime import datetime, timedelta
from threading import RLock

from kristal.application.pipeline.tasks import TaskHandler
from kristal.domain.memory.model import BuildInput, InputSegment, MemoryDraft, UserKey
from kristal.domain.models import Pool
from timem import Memory

LINK = "timem_stories.link"
PAGE = 500
SDK_PAGE = 1000


def _rows(segments):
    for s in segments:
        if s.entries:
            # Core's eight-input ingest treats chat excerpts as references. Preserve
            # the original entry roles and locators. Kristal keeps the IM segment.
            chat = s.kind == "conversation" and s.subtype == "chat.im"
            yield {
                "kind": "document" if chat else str(s.kind),
                "subtype": "doc" if chat else s.subtype,
                "owner_app_id": s.owner_app_id,
                "segment_id": s.segment_id,
                "observation_id": s.observation_id,
                "seq": s.seq,
                "utc_offset": s.utc_offset,
                "entries": s.entries,
            }


def _stories(rows):
    """Walk a read-only projection using public SDK results, never the summary as lineage."""
    if not rows:
        return
    # Host revisions choose the active snapshot. The temporary journal has no
    # revisions of its own. Give it one origin so we can page back in event time.
    entries = [
        (r["segment_id"], e)
        for r in rows
        for e in r["entries"]
        if e.get("role") not in ("system", "tool")
    ]
    if not entries:
        return
    origin = min(datetime.fromisoformat(e["at"]) for _, e in entries)
    with Memory() as m:
        owners = {}
        refs = m.ingest(rows, observed_at=origin)
        for ref, (sid, _) in zip(refs, entries, strict=True):
            if owners.setdefault(ref, sid) != sid:
                raise ValueError("An active entry has two different source segments")
        # A page bounds both story count and recent steps per story in 0.6.1.
        # Ask for overlapping earlier snapshots on overflow. A step's membership
        # is decided in event order and cannot change because of later evidence.
        before = None
        seen = set()
        while True:
            page = m.memories(limit=SDK_PAGE, as_of=before)
            if not page:
                break
            boundaries = []
            for story in page:
                highlights = set(story.highlights)
                recent = []
                ends = []
                for ep in story.episodes:
                    for part in ep.segments:
                        ends.append(part.end)
                        if part.link not in highlights:
                            recent.append(part.end)
                        if part.link not in seen:
                            seen.add(part.link)
                            yield story, ep, part, owners[part.ref]
                if story.truncated:
                    # Compressed highlights can reach far past the continuous
                    # page. Page back from the oldest ordinary step.
                    boundaries.append(min(recent) if recent else max(ends))
            if len(page) == SDK_PAGE:
                # The final story on a page has the oldest head.
                boundaries.append(max(ends))
            if not boundaries:
                break
            edge = max(boundaries)
            if before is not None and edge >= before:
                if edge <= origin:
                    break
                edge = before - timedelta(microseconds=1)
            before = edge
        # Never silently authorize an incomplete group on a saturated time tie.
        for ref in set(owners) - {link.ref for link in seen}:
            try:
                m.get(ref)
            except KeyError:  # Source event has not concluded yet.
                continue
            raise RuntimeError("Not all active entries were represented in TiMem stories")


def _members(rows, cache=False):
    groups = defaultdict(set)
    drafts = {}
    for story, ep, part, sid in _stories(rows):
        unit = "story:" + story.id
        groups[unit].add(sid)
        if cache:
            if unit not in drafts:
                drafts[unit] = (_header(story), [])
            drafts[unit][1].append(_hit(ep, part, sid))
    links = {unit: tuple(sorted(ids)) for unit, ids in groups.items() if len(ids) > 1}
    return links, {unit: draft for unit, draft in drafts.items() if unit in links}


def _segments(model, reader, key, ids):
    for i in range(0, len(ids), PAGE):
        for s in reader.segments_by_ids(key, ids[i : i + PAGE]):
            if (s.account_domain, s.user_id) != (key.account_domain, key.user_id):
                raise PermissionError("Wrong Kristal user")
            if s.superseded or not model.consumes(s.kind, s.subtype, s.owner_app_id):
                continue
            if not s.label.groups:
                raise PermissionError("Missing Kristal source label")
            yield s


class LinkStories(TaskHandler):
    """Native follow-up, just like Kristal's event assignment. No second store."""

    name = LINK
    pool = Pool.HEAVY

    def __init__(self, rt, model):
        self.rt, self.model = rt, model
        self._lock = RLock()
        # Shared hosts cache identifiers only. A private owner can instead reuse the
        # exact per-story outputs of one pass over its disposable local projection.
        self.private_owner = None
        self._cache = {}

    def lock_key(self, task):
        return f"{LINK}:{task.args['account_domain']}:{task.args['user_id']}"

    def clear(self, key=None):
        with self._lock:
            if key is None:
                self._cache.clear()
            else:
                self._cache.pop(key, None)

    def plan(self, key, reader):
        d, u = key.account_domain, key.user_id
        with self._lock:
            # Recovery can overlap segment ingestion. Discard a moving snapshot
            # before the expensive pass, then verify its revision again at commit.
            for _ in range(3):
                rev = self.rt.segments.latest_revision(d, u)
                prior = self._cache.get(key)
                if prior and prior[0] == rev:
                    return prior
                # Read only current heads, never superseded versions of an item.
                active = [
                    s.segment_id
                    for s in self.rt.segments.query_user(d, u, light=True)
                    if self.model.consumes(s.kind, s.subtype, s.owner_app_id)
                ]

                def sources(active):
                    for segment in _segments(self.model, reader, key, sorted(active)):
                        if self.private_owner and (
                            segment.owner_app_id != self.private_owner
                            or segment.visibility != "app"
                        ):
                            raise PermissionError(
                                "Private projection requires one app and app-only sources"
                            )
                        yield segment

                rows = list(_rows(sources(active)))
                if rev != self.rt.segments.latest_revision(d, u):
                    continue
                groups, drafts = _members(rows, bool(self.private_owner))
                if rev == self.rt.segments.latest_revision(d, u):
                    self._cache[key] = rev, groups, drafts
                    return self._cache[key]
            raise RuntimeError("Source revision changed during linking")

    def run(self, task):
        d, u = task.args["account_domain"], task.args["user_id"]
        key = UserKey(d, u)
        rt, mt = self.rt, self.model.memory_type
        cursor = rt.cursors.get(d, u, LINK)
        if cursor >= rt.segments.latest_revision(d, u):
            return
        rev, groups, _ = self.plan(key, rt.reader)
        # Diff against persisted memberships, including stories whose last edge vanished.
        old = {}
        labels = list(rt.reader.labels(key))
        after = None
        while labels:
            page = rt.memories.by_time(
                d, u, mt, labels, None, None, ["story"], PAGE, [], "desc", after
            )
            for rec in page:
                old[rec.unit] = tuple(sorted(sid for sid, _ in rec.sources))
            if len(page) < PAGE:
                break
            after = page[-1].time_key
        # A relabel can change the inputs without changing their IDs.
        touched = set()
        pos = cursor
        while pos < rev:
            batch = rt.reader.projected_changes(key, self.model, pos, PAGE)
            if batch.cursor_to <= pos:
                raise RuntimeError("Missing revision in the Kristal change log")
            touched.update(c.segment_id for c in batch.changes)
            pos = batch.cursor_to
        dirty = {
            unit: rev
            for unit in old.keys() | groups.keys()
            if old.get(unit) != groups.get(unit) or not touched.isdisjoint(groups.get(unit, ()))
        }
        if dirty:
            rt.dirty.mark(d, u, mt, dirty)
            for unit in dirty:
                rt.submit_build(d, u, mt, unit, task.lane, task.trace)
        rt.cursors.advance(d, u, LINK, cursor, rev)


def gather(model, key, unit, reader):
    kind, _, ident = unit.partition(":")
    cached = None
    if kind == "story":
        _, groups, drafts = model.linker.plan(key, reader)
        ids = groups.get(unit, ())
        cached = drafts.get(unit)
    elif kind == "segment":
        ids = (ident,)
    else:
        return BuildInput(key, unit)
    selected = list(_segments(model, reader, key, ids))
    if len(selected) != len(ids):
        return BuildInput(key, unit)
    primary = tuple(InputSegment.of(f"c{i}", s, "", "") for i, s in enumerate(selected))
    if cached is not None:
        return BuildInput(key, unit, primary=primary, extra={"projection": cached})
    return BuildInput(key, unit, primary=primary, extra={"rows": list(_rows(selected))})


def _header(story):
    return {
        "story_id": story.id,
        "current": story.current.id if story.current else None,
        "overview": story.overview,
        "truncated": story.truncated,
    }


def _hit(ep, part, sid):
    ref = part.ref
    a, b = part.interval
    text = ("[reference] " if ep.phase == "reference" else "") + part.text
    return {
        "id": f"{ref.stream}/{ref.source}/{part.part}",
        "segments": [sid],
        "text": text,
        "data": {
            "stream": ref.stream,
            "at": a.isoformat(),
            "end": b.isoformat(),
            "locators": [part.locator],
            "status": part.status,
            "phase": ep.phase,
            "episode": ep.id,
        },
    }


def generate(inp):
    kind, ident = inp.unit.split(":", 1)
    cached = inp.extra.get("projection")
    if cached is not None:
        header, parts = cached
        hits = list(parts)
    else:
        # Shared hosts must rederive without context outside this record.
        hits = []
        header = None
        for story, ep, part, sid in _stories(inp.extra.get("rows", [])):
            if kind == "story" and story.id != ident:
                continue
            header = header or _header(story)
            hits.append(_hit(ep, part, sid))
    if not hits:
        return []
    hits.sort(key=lambda h: (h["data"]["at"], h["id"]))
    ids = tuple(dict.fromkeys(sid for hit in hits for sid in hit["segments"]))
    # A host label and the reverse index used for immediate revocation must
    # cover every contributing input, including those absent from the summary.
    if set(ids) != {s.segment_id for s in inp.primary}:
        return []
    data = {"kind": kind, "hits": hits}
    if kind == "story":
        data.update(header)
    return [
        MemoryDraft(
            content_template=content(hits),
            data=data,
            level=kind,
            start_at=min(datetime.fromisoformat(h["data"]["at"]) for h in hits),
            end_at=max(datetime.fromisoformat(h["data"]["end"]) for h in hits),
            sources=tuple((sid, 1.0) for sid in ids),
        )
    ]


def content(hits):
    return "\n".join(f"[{h['data']['at']}] {h['text']}" for h in hits)
