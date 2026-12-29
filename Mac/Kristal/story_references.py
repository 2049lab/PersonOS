"""Read-only material comparison over the caller's already authorized rows.

Results describe text in a source, never a belief, speaker identity or causal link.
The caller owns snapshot validation. This module opens no files and retains no index.
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
import math
import re
from typing import Iterable, Mapping

from story_index import NAMES, ORIGINAL_PAGE

DEFAULT_SOURCES = ("Sayver", "Feishu", "REDoc")
SOURCES = frozenset((*DEFAULT_SOURCES, "image", "video", "browser"))
EXCLUDED = ("agent.session", "chat.im")


@dataclass(frozen=True)
class ReferenceQuery:
    """All independent literal phrases must fit in one window in [start, end) Unix seconds."""

    phrases: tuple[str, ...]
    start: float | None = None
    end: float | None = None
    sources: tuple[str, ...] = DEFAULT_SOURCES
    window: int = 180
    limit: int = 6

    def __post_init__(self):
        if isinstance(self.phrases, str) or len(self.phrases) < 2:
            raise ValueError("Provide at least two independent phrases")
        words = [p.strip().casefold() for p in self.phrases]
        if any(not w or any(w in v for j, v in enumerate(words) if i != j) for i, w in enumerate(words)):
            raise ValueError("Duplicate, empty or nested phrases are not independent")
        if not set(self.sources) <= SOURCES:
            raise ValueError("Unsupported material source")
        if any(t is not None and (type(t) not in (int, float) or not math.isfinite(t))
               for t in (self.start, self.end)):
            raise ValueError("Date bounds must be finite Unix timestamps")
        if type(self.window) is not int or self.window < 1 or type(self.limit) is not int or self.limit < 1:
            raise ValueError("Window and limit must be positive integers")


def _timestamp(value):
    if not isinstance(value, str):
        return None
    try:
        date = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return date.timestamp() if date.tzinfo is not None else None
    except (ValueError, OverflowError):
        return None


def _pieces(row, kind):
    """Match a single speaker turn without including role labels or crossing a turn boundary."""
    text = row.get("text", "")
    if not text:
        if kind not in ("Sayver", "Feishu"):
            return
        cursor = 0
        for turn in row.get("turns", ()):
            words, role, at = turn.get("text"), turn.get("role"), turn.get("at")
            if not all(isinstance(value, str) for value in (words, role, at)):
                return
            # story_index.source renders timestamp, role and words with double spaces.
            cursor += len(at) + len(role) + 4
            if role not in ("assistant", "system", "tool") and not turn.get("withheld"):
                yield words, at, cursor, "turn"
            cursor += len(words) + 1
        return
    meta = row["origin"]
    basis = "document"
    if kind == "browser":
        # Browser AI conversations share this source. Plain inputs() rows have
        # lost the clip kind and annotation boundary, so require both explicitly.
        if row.get("reference_kind") not in ("page", "highlight"):
            return
        original = row.get("reference_text")
        if not original or not text.startswith(original):
            return
        text, basis = original, "clip"
    elif kind in ("image", "video"):
        if not row.get("details", {}).get("readable") or meta.get("clock") not in (
            "exif_with_offset", "quicktime_with_offset"
        ):
            return
        # The visible index may combine a caption, a note and OCR, never imply pure OCR.
        basis = "media_index"
        if row["details"].get("labels"):
            text = text.lstrip()  # source() trims the body when appending labels.
    yield text, row.get("at"), 0, basis


def _snippet(text, pattern, count, width):
    # Literal alternatives consume non-overlapping spans. The last occurrence of
    # each phrase gives the tightest possible left boundary for the current end.
    latest = {}
    for match in pattern.finditer(text):
        latest[match.lastindex] = match.start()
        if len(latest) < count:
            continue
        left, right = min(latest.values()), match.end()
        if right - left > width:
            continue
        padding = min(36, (width - (right - left)) // 2)
        start = max(0, left - padding)
        part = text[start:right + padding]
        return start + len(part) - len(part.lstrip()), part.strip()
    return None


def _rank(hit):
    return -hit["at"], hit["source"], hit["start"]


def references(rows: Iterable[dict], queries: Mapping[str, ReferenceQuery]) -> dict[str, list[dict]]:
    """Scan once. Keep one recent passage per original per question.

    source is the indexed original ID. start counts Unicode scalars in its rendered
    text and offset is the zero-based original page. Document times date the
    record, not a particular sentence or revision. Media and clips require opt-in.
    """
    hits = {key: {} for key in queries}
    by_source = {}
    for key, query in queries.items():
        words = [p.strip() for p in query.phrases]
        pattern = re.compile("|".join(f"({re.escape(w)})" for w in words), re.IGNORECASE)
        needles = sorted((w.casefold() for w in words), key=len, reverse=True)
        for kind in set(query.sources):
            by_source.setdefault(kind, []).append((key, query, needles, pattern))

    for row in rows:
        meta = row["origin"]
        kind, subtype = meta["library"], meta["subtype"]
        if kind == "PersonOS" and meta.get("channel") == "browser":
            kind = "browser"
        if (kind not in by_source or subtype in EXCLUDED or row.get("sub") in EXCLUDED
                or row.get("owner_turns") or not row.get("external")):
            continue
        source = row["external"]
        name = "网页剪藏" if kind == "browser" else NAMES.get(kind, kind)
        for text, stamp, base, basis in _pieces(row, kind):
            at = _timestamp(stamp)
            if at is None or not text:
                continue
            folded = text.casefold()
            for key, query, needles, pattern in by_source[kind]:
                if (query.start is not None and at < query.start) or (query.end is not None and at >= query.end):
                    continue
                if not all(w in folded for w in needles):
                    continue
                match = _snippet(text, pattern, len(needles), query.window)
                if match is None:
                    continue
                relative, quote = match
                start = base + relative
                hit = dict(source=source, name=name, kind=kind, at=at, basis=basis,
                           quote=quote, start=start, offset=start // ORIGINAL_PAGE, original=meta.get("original"))
                if kind == "video" and meta.get("frame") is not None:
                    hit["frame"] = meta["frame"]
                found = hits[key]
                if source not in found or _rank(hit) < _rank(found[source]):
                    found[source] = hit
                    if len(found) > query.limit:
                        del found[max(found, key=lambda k: _rank(found[k]))]
    return {key: sorted(found.values(), key=_rank) for key, found in hits.items()}
