"""Search authorized passages in memory when the optional hybrid API is absent.

No secondary store, model calls or background writer. Original window numbers
and reading part numbers are assigned by the caller and kept intact.
"""

from __future__ import annotations

import re
from datetime import datetime
from secrets import token_hex
from typing import NamedTuple


class _Source(NamedTuple):
    at: datetime
    parts: tuple[str, ...]
    order: str


class _Hit(NamedTuple):
    item: str
    version: int
    raw: bool
    part: int
    parts: tuple[int, ...]
    segment: str
    vector: None = None


def _cue(word):
    # Keep a code such as Z17 distinct from Z178, including in adjacent CJK text.
    escaped = re.escape(word)
    if word.isascii() and any(ch.isdigit() for ch in word):
        escaped = r"(?<![a-z0-9_])" + escaped + r"(?![a-z0-9_])"
    return re.compile(escaped, re.IGNORECASE)


class LiteralMemory:
    """One serial reader over a single authorized snapshot."""

    connected = False

    def __init__(self):
        self._entries = {}

    def close(self):
        self._entries.clear()

    def prepare(self, revisions, versions, load, *, originals=None, load_originals=None):
        self.close()
        entries = {}
        for item, revision in revisions.items():
            source = load(item)
            entries[item] = (revision, versions[item], source, None)
        if originals:
            for doc in load_originals(list(originals)):
                item = doc["item"]
                revision, version, source, raw = entries[item]
                if version != doc["version"] or raw is not None:
                    raise ValueError("Inconsistent original")
                original = _Source(doc["at"], tuple(doc["chunks"]), doc["order"])
                entries[item] = (revision, version, source, original)
        self._entries = entries

    def context(self, term, *, allowed, limit, readings=True, vectors=False, executor=None):
        cues = [_cue(word) for word in dict.fromkeys(term.split())]
        if not cues or limit < 1:
            return []
        matches = []
        for item, (revision, version, reading, original) in self._entries.items():
            if item not in allowed or allowed[item] != revision:
                continue
            for raw, source in ((False, reading if readings else None), (True, original)):
                if source is None:
                    continue
                indices = tuple(i for i, text in enumerate(source.parts)
                                if all(cue.search(text) for cue in cues))
                if indices:
                    hit = _Hit(item, version, raw, indices[0], indices[1:], token_hex(16))
                    matches.append((-source.at.timestamp(), source.order, hit))
                    break
        matches.sort()
        return [hit for _, _, hit in matches[:limit]]


try:
    from kristal.starter.passages import PassageMemory, PassageSource
except ModuleNotFoundError as exc:
    # A broken dependency inside an installed extension is a build error.
    if exc.name not in ("kristal", "kristal.starter.passages"):
        raise
    PassageMemory = LiteralMemory
    PassageSource = _Source

HYBRID = PassageMemory is not LiteralMemory
