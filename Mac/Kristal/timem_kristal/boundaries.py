"""Kristal ObservationProfile extension. A boundary can never cut a source unit."""

from __future__ import annotations

import re
from dataclasses import dataclass, replace

from kristal.domain.observation.kinds.common import GapDurationSegmentation
from kristal.domain.observation.model import SegmentDraft, SegmentPlan

HEADING = re.compile(r"^ {0,3}(#{1,3})\s+\S")


def sections(text):
    """Offsets, preserving code, tables, preamble and whitespace verbatim."""
    cuts = [0]
    position = 0
    fence = None
    seen_body = False
    for line in text.splitlines(keepends=True):
        stripped = line.lstrip()
        if fence:
            if stripped.startswith(fence):
                fence = None
        elif stripped.startswith(("```", "~~~")):
            fence = stripped[:3]
            seen_body = True
        elif HEADING.match(line):
            if seen_body:
                cuts.append(position)
            seen_body = False
        elif stripped:
            seen_body = True
        position += len(line)
    return list(zip(cuts, cuts[1:] + [position])) if position else []


def turns(units, agent):
    blocks = []
    for unit in units:
        if not blocks or not agent or unit.role != "assistant":
            blocks.append([])
        blocks[-1].append(unit)
    return blocks


@dataclass(frozen=True)
class Structure(GapDurationSegmentation):
    kind: str = "conversation/agent.session"
    decide: object = None

    def groups(self, units):
        """Only hard boundaries here. Topic changes are assessed inside these groups."""
        agent = self.kind == "conversation/agent.session"
        chats = self.kind == "conversation/chat.im"
        timed = self.kind in ("conversation/transcript.ambient", "media/audio", "media/video")
        events = []
        ordered = sorted(units, key=lambda u: (u.at, u.seq, u.ref.locator))
        for block in turns(ordered, agent):
            u = block[0]
            if events:
                prev = events[-1][-1][-1]
                delta = (u.at - prev.end).total_seconds()
                split = u.group != prev.group or u.item_id != prev.item_id
                if chats or agent or timed:
                    split = split or delta > self.gap
                if self.kind == "media/image":
                    split = True
                if self.kind in ("document/doc", "document/note", "media/file"):
                    split = (
                        split
                        or (not self.decide and bool(HEADING.match(u.text)))
                        or u.locator.get("pages") != prev.locator.get("pages")
                    )
                if self.kind.startswith("media/") and u.locator.get(
                    "file_index"
                ) != prev.locator.get("file_index"):
                    split = True
                if not split:
                    events[-1].append(block)
                    continue
            events.append([block])
        return events

    def plan(self, units, tail, now):
        closed = []
        for blocks in self.groups(units):
            starts = [0]
            if self.decide and len(blocks) > 1:
                starts = list(self.decide(self.kind, blocks))
                if (
                    not starts
                    or starts[0] != 0
                    or any(type(x) is not int or x < 0 or x >= len(blocks) for x in starts)
                    or sorted(set(starts)) != starts
                ):
                    raise ValueError("Invalid boundary")
            for lo, hi in zip(starts, starts[1:] + [len(blocks)]):
                closed.append(SegmentDraft(tuple(u for block in blocks[lo:hi] for u in block)))
        pending = ()
        if closed and self.silence > 0 and not self._silent(closed[-1].units, tail, now):
            pending = closed.pop().units
        return SegmentPlan(tuple(closed), pending)

    def affected(self, closed, new_units):
        items = {u.item_id for u in new_units}
        return [s for s in closed if not s.superseded and items.intersection(s.item_ids)]


def policy(kind, decide=None, *, sealed=False):
    gaps = {
        "conversation/agent.session": 86400,
        "conversation/chat.im": 7200,
        "conversation/transcript.ambient": 180,
        "media/audio": 180,
        "media/video": 60,
    }
    if kind not in gaps and kind not in {
        "media/file",
        "media/image",
        "document/doc",
        "document/note",
    }:
        raise ValueError("No source strategy")
    return Structure(
        kind=kind,
        gap=gaps.get(kind, 0),
        silence=0 if sealed or kind not in gaps else 600,
        decide=decide,
    )


def extend(profile, decide=None, *, sealed=False):
    """Keep native extraction, rendering and attribution, replace the cut policy."""
    return replace(
        profile,
        segmentation=policy(
            profile.selector,
            decide,
            sealed=sealed,
        ),
    )
