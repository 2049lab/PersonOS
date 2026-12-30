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
    title: str = ""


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


_QUESTION = re.compile(r"[?？]|怎么|什么|哪里|哪儿|哪[个些位天次家种]|多少|如何|谁|是否|几[点月号天次个]|为何|吗[。！]?$")
_PARTS = re.compile(r"请问|帮我|我想知道|到底|什么|哪儿|哪[里个些位天次家种]|多少|怎么|如何|是否|为何|几[点月号天次个]|[的了在去吗呢呀谁]")
_HAN = re.compile(r"[\u3400-\u9fff]{2,}")
_ID = re.compile(r"[a-zA-Z0-9]+(?:[-_][a-zA-Z0-9]+)*")


class QuestionTerms:
    """A bounded lexical fallback for Chinese questions. Never synthesize answer text."""

    def __init__(self, term):
        self.codes = [_cue(w) for w in _ID.findall(term) if any(c.isdigit() for c in w)]
        words = _HAN.findall(_PARTS.sub(" ", term))
        pairs = dict.fromkeys(w[i:i+2] for w in words for i in range(len(w)-1))
        self.pairs = tuple(pairs)[:32]

    def locate(self, text, title=""):
        positions = []
        for code in self.codes:
            match = code.search(text)
            if match is None:
                return None
            positions.append(match.span())
        hits = [(i, i + 2) for pair in self.pairs if (i := text.find(pair)) >= 0]
        if not hits and not positions:
            return None
        # A heading can disambiguate a real body hit. It cannot supply the
        # only match, satisfy a missing identifier or move a quote's offsets.
        extra = min(2, sum(p in title and p not in text for p in self.pairs)) if title else 0
        minimum = min(len(self.pairs), 1 if self.codes or extra else 2) + len(positions)
        if len(hits) + len(positions) < minimum:
            return None
        # Rank the strongest contiguous evidence first. Keep a partial match
        # below every exact phrase and return a literal range in the original.
        spans = sorted(positions + hits)
        first = 0
        best = None
        for last, (_, right) in enumerate(spans):
            while first < last and right - spans[first][0] > 180:
                first += 1
            count = last - first + 1
            start = spans[first][0]
            if count < minimum or any(a < start or b > right for a, b in positions):
                continue
            if best is None or count > best[0]:
                best = count, start, right
        if best is None:
            return None
        score, start, end = best
        return (score + 0.8 * extra) / (1 + len(self.pairs) + len(self.codes)), start, end


class PassageQuery:
    """Locate the actual scalars to quote. Never rewrite indexed text or identifiers."""

    def __init__(self, term):
        self.term = term
        self.words = tuple(dict.fromkeys(term.split()))
        self.cues = tuple(map(_cue, self.words))
        self.phrase = _cue(term)
        self.question = QuestionTerms(term) if _QUESTION.search(term) and _HAN.search(term) else None
        self.near = None
        if re.fullmatch(r"[\u3400-\u9fff]{2,8}", term):
            # Preserve every character, in order and within one statement. A lexical
            # gap needs two characters on either side. Shorter words allow spacing only.
            patterns = [r"[ \t·]{0,2}".join(term)]
            patterns.extend(term[:i] + r"[\u3400-\u9fff0-9a-zA-Z \t·、，]{1,8}" + term[i:]
                            for i in range(2, len(term) - 1))
            self.near = re.compile("|".join(patterns))

    def locate(self, text, title=""):
        """Return match strength and the original half-open span, or None."""
        if self.question:
            if exact := self.phrase.search(text):
                return 3, *exact.span()
            return self.question.locate(text, title)
        if self.near:
            start = text.find(self.term)
            if start >= 0:
                return 3, start, start + len(self.term)
            if self.term[0] in text and self.term[-1] in text and (m := self.near.search(text)):
                return 1, m.start(), m.end()
            return None
        if not self.cues:
            return None
        if len(self.cues) == 1:
            match = self.cues[0].search(text)
            return (3, *match.span()) if match else None
        matches = []
        for cue in self.cues:
            if not (match := cue.search(text)):
                return None
            matches.append(match)
        if match := self.phrase.search(text):
            return 3, *match.span()
        return 2, min(m.start() for m in matches), max(m.end() for m in matches)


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
                original = _Source(doc["at"], tuple(doc["chunks"]), doc["order"], doc.get("title", ""))
                entries[item] = (revision, version, source, original)
        self._entries = entries

    def context(self, term, *, allowed, limit, readings=True, vectors=False, executor=None, query=None):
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
                score = 0
                if query and query.question:
                    ranks = [(match[0], i) for i, text in enumerate(source.parts)
                             if (match := query.locate(text, source.title if raw else ""))]
                    ranks.sort(key=lambda pair: -pair[0])
                    indices = tuple(i for _, i in ranks)
                    if ranks:
                        score = ranks[0][0]
                else:
                    indices = tuple(i for i, text in enumerate(source.parts)
                                    if (query.locate(text) if query else all(cue.search(text) for cue in cues)))
                if indices:
                    hit = _Hit(item, version, raw, indices[0], indices[1:], token_hex(16))
                    matches.append((-score, -source.at.timestamp(), source.order, item, hit))
                    break
        matches.sort()
        return [row[-1] for row in matches[:limit]]


try:
    from kristal.starter.passages import PassageMemory, PassageSource
except ModuleNotFoundError as exc:
    # A broken dependency inside an installed extension is a build error.
    if exc.name not in ("kristal", "kristal.starter.passages"):
        raise
    PassageMemory = LiteralMemory
    PassageSource = _Source

HYBRID = PassageMemory is not LiteralMemory
