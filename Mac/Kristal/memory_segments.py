"""Produce native Kristal segments from a sealed PersonOS observation snapshot."""

import collections
import hashlib
import json
import re
import sqlite3
from dataclasses import replace
from datetime import UTC, datetime

from kristal.domain.observation.kinds.audio import audio_profile
from kristal.domain.observation.kinds.conversation import (
    agent_session_profile,
    transcript_profile,
)
from kristal.domain.observation.kinds.document import doc_profile, note_profile
from kristal.domain.observation.kinds.media import (
    file_profile,
    image_profile,
    video_profile,
)
from kristal.domain.observation.model import Segment, TailState, Unit
from memory_build import encode, safe
from timem.production import BOUNDARIES, MILESTONES, boundaries
from timem_kristal.boundaries import extend, sections
from vertical_context import im_profile

STAMP = re.compile(
    r"(?m)^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)) (user|participant) "
)
PROFILES = {
    "agent.session": agent_session_profile,
    "chat.im": im_profile,
    "transcript.ambient": transcript_profile,
    "doc": doc_profile,
    "note": note_profile,
    "image": image_profile,
    "video": video_profile,
    "audio": audio_profile,
    "file": file_profile,
}


def compact(text, n):
    if len(text) <= n:
        return text
    return text[: n * 3 // 4] + "…" + text[-(n // 4) :]


def excerpt(kind, blocks):
    if kind == "conversation/agent.session":
        return [
            [
                (u.role, compact(safe(u.text), 1100 if u.role == "user" else 240))
                for u in block
            ]
            for block in blocks
        ]
    if kind in {"document/doc", "document/note", "media/file"}:
        return [compact(safe(block[0].text), 190) for block in blocks]
    return [
        [u.at.isoformat(), u.role, compact(safe(u.text), 220)]
        for block in blocks
        for u in block
    ]


def unit(s, seq, loc, at, body, role=None):
    source = s.sources[0]
    return Unit(
        source["item_id"],
        source["item_version"],
        loc,
        at,
        None,
        ({"type": "text", "text": body},),
        next(iter(s.label.groups)),
        s.utc_offset,
        s.start_at,
        role=role,
        seq=seq,
        content_rev=hashlib.sha256(
            encode([at.isoformat(), role, body]).encode()
        ).hexdigest()[:20],
    )


def restore(group, kind, payload):
    first = group[0]
    units = []
    parents = {}
    if kind in {"agent.session", "transcript.ambient"}:
        source = payload[first.sources[0]["item_id"]]
        refs = {
            json.loads(ref.locator)["message_id"]: (ref, s)
            for s in group
            for ref in s.unit_refs
        }
        if len(refs) != sum(len(s.unit_refs) for s in group):
            raise ValueError("Repeated source message")
        for n, message in enumerate(source["messages"]):
            mid = message["id"]
            if mid not in refs:
                continue
            ref, s = refs[mid]
            body = message["content"][0]["text"]
            if body not in s.text or len(message["content"]) != 1:
                raise ValueError("Different source")
            u = unit(
                s,
                n,
                json.loads(ref.locator),
                datetime.fromisoformat(message["at"]),
                body,
                message["role"],
            )
            units.append(u)
            parents[u.ref] = [s.segment_id]
        if len(units) != len(refs):
            raise ValueError("Unresolved message")
    elif kind == "chat.im":
        raw = payload[first.sources[0]["item_id"]]["content"][0]["text"]
        # The old document renderer inserted line breaks inside some messages.
        # Only accept restored raw text with identical non-space characters.
        if "".join(raw.split()) != "".join("".join(s.text.split()) for s in group):
            raise ValueError("Different chat text")
        offsets = []
        last = 0
        for s in group:
            end = last + len("".join(s.text.split()))
            offsets.append((last, end, s.segment_id))
            last = end
        pos = 0
        marks = list(STAMP.finditer(raw))
        if not marks or marks[0].start() != 0:
            raise ValueError("Unrecognised chat header")
        for n, m in enumerate(marks):
            end = marks[n + 1].start() if n + 1 < len(marks) else len(raw)
            body = raw[m.end() : end].rstrip("\n")
            u = unit(
                first,
                n,
                {"chars": [m.start(), end]},
                datetime.fromisoformat(m[1]),
                body,
                m[2],
            )
            units.append(u)
            stop = pos + len("".join(raw[m.start() : end].split()))
            parents[u.ref] = [sid for a, b, sid in offsets if a < stop and pos < b]
            pos = stop
    else:
        for a, b in sections(first.text):
            u = unit(
                first,
                len(units),
                {"segment": first.segment_id, "chars": [a, b]},
                first.start_at,
                first.text[a:b],
            )
            units.append(u)
            parents[u.ref] = [first.segment_id]
    return units, parents


def batches(rows, maximum, chars):
    buf = []
    size = 0
    for row in rows:
        length = len(encode(row[-1][1]))
        if buf and (size + length > chars or len(buf) == maximum):
            yield buf
            buf = []
            size = 0
        buf.append(row)
        size += length
    if buf:
        yield buf


def identity(blocks):
    return hashlib.sha256(
        encode(
            [(u.item_id, u.rev, u.ref.locator) for block in blocks for u in block]
        ).encode()
    ).hexdigest()


class Cutting:
    def __init__(self, build, only=None):
        self.build = build
        self.plans = {}
        self.milestones = {}
        self.jobs = collections.defaultdict(list)
        self.lines = []
        self.passthrough = []
        self.profiles = {
            k: extend(factory(build.model.model), self.decide, sealed=True)
            for k, factory in PROFILES.items()
        }
        groups = collections.defaultdict(list)
        with sqlite3.connect(
            (build.folder / "inputs.db").as_uri() + "?mode=ro", uri=True
        ) as conn:
            payload = {
                i: json.loads(p)
                for i, p in conn.execute(
                    "select item_id,payload from kristal_items where kind='conversation' or json_extract(metadata,'$.library')='Hi'"
                )
            }
        for s in build.ss:
            lib = build.info(s)["library"]
            kind = "chat.im" if lib == "Hi" else s.subtype
            if only and kind not in only:
                continue
            if kind in {"agent.session", "transcript.ambient", "chat.im"}:
                groups[kind, s.observation_id].append(s)
            elif kind in {"doc", "note"} and len(sections(s.text)) > 1:
                groups[kind, s.segment_id].append(s)
            else:
                # The snapshot gives a single OCR frame, image or intact prose block.
                # Preserve its exact original identity and locator after planning.
                entry = s.entries[0]
                atomic = Unit(
                    s.sources[0]["item_id"],
                    s.sources[0]["item_version"],
                    entry["source"].get("locator", {}),
                    s.start_at,
                    s.end_at,
                    tuple(entry["content"]),
                    next(iter(s.label.groups)),
                    s.utc_offset,
                    s.start_at,
                )
                planned = self.profiles[kind].segmentation.plan(
                    [atomic], TailState(None), s.end_at
                )
                if len(s.entries) != 1 or len(planned.closed) != 1 or planned.tail:
                    raise ValueError("Non-atomic material")
                self.passthrough.append(s)
        stats = collections.Counter()
        for (kind, _), sources in groups.items():
            sources.sort(key=lambda s: s.seq)
            if len({(s.label, s.sources[0]["item_id"]) for s in sources}) != 1:
                raise ValueError("Mixed source")
            units, parents = restore(sources, kind, payload)
            self.lines.append((kind, sources, units, parents))
            stats[kind] += len(units)
            for blocks in self.profiles[kind].segmentation.groups(units):
                if not self.should_split(kind, blocks):
                    continue
                ident = identity(blocks)
                source = self.profiles[kind].segmentation.kind
                content = excerpt(source, blocks)
                fp = hashlib.sha256(
                    encode(
                        [ident, source, content, BOUNDARIES, build.model.model.version]
                    ).encode()
                ).hexdigest()
                self.jobs[kind].append(
                    (ident, fp, build.info(sources[0])["library"], (source, content))
                )
        print(
            "units", dict(stats), "planning", {k: len(v) for k, v in self.jobs.items()}
        )

    @staticmethod
    def should_split(kind, blocks):
        if len(blocks) < 2:
            return False
        return not (kind in {"chat.im", "transcript.ambient"} and len(blocks) < 5)

    def decide(self, kind, blocks):
        if not self.should_split(kind.split("/")[-1], blocks):
            return [0]
        key = identity(blocks)
        return self.milestones.get(key, self.plans[key])

    def plan(self, stage, workers):
        def generate(batch):
            results = boundaries(
                self.build.model.model, [(i, *payload) for i, fp, lib, payload in batch]
            )
            return {i: result for i, result in results.items()}

        def pending():
            known = {
                i: (fp, json.loads(answer))
                for i, fp, answer in self.build.store.execute(
                    "select id,hash,answer from results where stage=?", (stage,)
                )
            }
            todo = []
            for kind, group in sorted(self.jobs.items()):
                remain = []
                for row in group:
                    i, fp = row[:2]
                    if i in known and known[i][0] == fp:
                        self.plans[i] = known[i][1]
                    else:
                        remain.append(row)
                todo.extend(batches(remain, 12, 16000))
            return todo

        todo = pending()
        if todo and not workers:
            raise ValueError("Incomplete source boundaries")
        if todo:
            print(stage, "batches", len(todo))
            self.build.run(stage, todo, generate, workers)
        todo = pending()
        if todo:
            self.build.run(
                stage, [[r] for batch in todo for r in batch], generate, workers
            )
        if pending():
            raise ValueError("Missing cut decisions")

    def stages(self, workers):
        rows = []
        refs = {}
        for kind, sources, units, parents in self.lines:
            if kind != "agent.session":
                continue
            for blocks in self.profiles[kind].segmentation.groups(units):
                if len(blocks) < 2:
                    continue
                ident = identity(blocks)
                starts = self.plans[ident]
                self.milestones[ident] = list(starts)
                for a, b in zip(starts, starts[1:] + [len(blocks)]):
                    if b - a < 3:
                        continue
                    group = blocks[a:b]
                    key = identity(group)
                    content = [
                        [
                            (
                                u.role,
                                compact(
                                    safe(u.text), 1800 if u.role == "user" else 480
                                ),
                            )
                            for u in block
                        ]
                        for block in group
                    ]
                    fp = hashlib.sha256(
                        encode(
                            [key, content, MILESTONES, self.build.model.model.version]
                        ).encode()
                    ).hexdigest()
                    rows.append((key, fp, "PersonOS", (kind, content)))
                    refs[key] = (ident, a)

        def pending():
            known = {
                i: (fp, json.loads(answer))
                for i, fp, answer in self.build.store.execute(
                    "select id,hash,answer from results where stage='milestones'"
                )
            }
            todo = []
            for row in rows:
                key, fp = row[:2]
                if key not in known or known[key][0] != fp:
                    todo.append(row)
                    continue
                ident, a = refs[key]
                self.milestones[ident] = sorted(
                    set(self.milestones[ident] + [a + x for x in known[key][1]])
                )
            return todo

        def infer(batch):
            return boundaries(
                self.build.model.model,
                [(i, *payload) for i, fp, lib, payload in batch],
                milestones=True,
            )

        if pending() and workers:
            self.build.run("milestones", batches(pending(), 6, 16000), infer, workers)
        if pending():
            raise ValueError("Missing progress boundaries")

    def build_segments(self):
        results = {s.segment_id: (s, [s.segment_id]) for s in self.passthrough}
        origin = {}
        now = datetime.now(UTC)
        for kind, sources, units, parents in self.lines:
            base = sources[0]
            profile = self.profiles[kind]
            plan = profile.segmentation.plan(units, TailState(None), now)
            if plan.tail or collections.Counter(
                u.ref for d in plan.closed for u in d.units
            ) != collections.Counter(u.ref for u in units):
                raise ValueError("Coverage")
            if kind in ("doc", "note") and len(plan.closed) == 1:
                results[base.segment_id] = (base, [base.segment_id])
                continue
            if kind == "agent.session":
                original = [
                    u.ref
                    for u in sorted(units, key=lambda u: (u.at, u.seq, u.ref.locator))
                ]
                if original != [u.ref for d in plan.closed for u in d.units] or any(
                    d.units[0].role == "assistant" for d in plan.closed[1:]
                ):
                    raise ValueError("Answer separated from question")
            for n, draft in enumerate(plan.closed):
                refs = list(
                    dict.fromkeys(sid for u in draft.units for sid in parents[u.ref])
                )
                key = draft.key(base.observation_id)
                sid = Segment.segment_id_of(key)
                if sid in results:
                    raise ValueError("Overlapping segment IDs")
                rendered = profile.renderer.render(draft)
                link = dict(base.sources[0])
                if kind in ("agent.session", "transcript.ambient"):
                    ids = [u.locator["message_id"] for u in draft.units]
                    link["locator"] = (
                        {"message_ids": [ids[0], ids[-1]]}
                        if len(ids) > 1
                        else {"message_id": ids[0]}
                    )
                if kind in ("doc", "note"):
                    text = "".join(u.content[0]["text"] for u in draft.units)
                elif kind in {"chat.im", "transcript.ambient"}:
                    # Exact dates and subsecond times stay on entries and unit references.
                    text = "\n".join(
                        "["
                        + u.at.astimezone().strftime("%H:%M:%S")
                        + "] "
                        + ("user" if u.role == "user" else "participant")
                        + " | "
                        + u.content[0]["text"]
                        for u in draft.units
                    )
                else:
                    text = "\n".join(
                        f"[{u.at.isoformat()}] {u.role} | " + u.content[0]["text"]
                        for u in draft.units
                    )
                row = replace(
                    base,
                    segment_key=key,
                    segment_id=sid,
                    entries=rendered.entries,
                    text=text,
                    start_at=draft.start,
                    end_at=draft.end,
                    unit_refs=draft.refs,
                    sources=[link],
                    seq=n,
                    persons=rendered.persons,
                    person_hints=rendered.person_hints,
                    revision=0,
                    created_at="",
                    title="",
                    summary="",
                    points=[],
                    tags=[],
                    supersedes=[],
                )
                results[sid] = (row, refs)
                origin[sid] = (base.seq, n)
        by_line = collections.defaultdict(list)
        for row, refs in results.values():
            by_line[row.observation_id].append(row)
        ordered = []
        for rows in by_line.values():
            rows.sort(key=lambda s: origin.get(s.segment_id, (s.seq, 0)))
            ordered.extend(replace(row, seq=index) for index, row in enumerate(rows))
        parents = {sid: refs for sid, (_, refs) in results.items()}
        print(
            "new segments",
            len(ordered),
            dict(
                collections.Counter(
                    (self.build.info(s)["library"], s.subtype) for s in ordered
                )
            ),
        )
        return ordered, parents
