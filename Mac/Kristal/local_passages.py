"""Search authorized passages in memory when the optional hybrid API is absent.

No secondary store, model calls or background writer. Original window numbers
and reading part numbers are assigned by the caller and kept intact.
"""

from __future__ import annotations

import re
from bisect import insort
from datetime import datetime
from heapq import nsmallest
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
    locations: dict | None = None


def _cue(word, *, identifier=False):
    # Keep a code such as Z17 distinct from Z178, including in adjacent CJK text.
    escaped = re.escape(word)
    if identifier or (word.isascii() and any(ch.isdigit() for ch in word)):
        escaped = r"(?<![a-z0-9_])" + escaped + r"(?![a-z0-9_])"
    return re.compile(escaped, re.IGNORECASE)


_QUESTION = re.compile(r"[?？]|怎么|什么|哪里|哪儿|哪[个些位天次家种]|多少|如何|谁|是否|几[点月号天次个]|为何|吗[。！]?$")
_PARTS = re.compile(r"请问|帮我|我想知道|到底|什么|哪儿|哪[里个些位天次家种]|多少|怎么|如何|是否|为何|几[点月号天次个]|[的了在去吗呢呀谁]")
_HAN = re.compile(r"[\u3400-\u9fff]{2,}")
_ID = re.compile(r"[a-zA-Z0-9]+(?:[-_][a-zA-Z0-9]+)*")


class QuestionTerms:
    """A bounded lexical fallback for Chinese questions. Never synthesize answer text."""

    def __init__(self, term):
        tokens = tuple(dict.fromkeys(_ID.findall(term)))
        self.codes = [_cue(w) for w in tokens if any(c.isdigit() for c in w)]
        self.names = [_cue(w, identifier=True) for w in tokens if len(w) > 1 and not any(c.isdigit() for c in w)]
        words = _HAN.findall(_PARTS.sub(" ", term))
        pairs = dict.fromkeys(w[i:i+2] for w in words for i in range(len(w)-1))
        self.terms = tuple(pairs)[:32]
        # Temporal scope belongs to the request. A request for the original
        # proposal is different from a request to compare it with an amendment.
        self.history = bool(re.search(
            r"最早|起初|最初|当初|原先|原来|原定|原版|一开始|此前|早期|历史|旧版|草稿|初稿|"
            r"草案|曾经|之前|先.{0,25}(?:又|后来|再)|从.{1,30}(?:到|改|变)|前后|变更过程", term))
        self.current = not self.history and bool(re.search(
            r"当前|现在|目前|如今|现行|最新|最后|最终|正式|生效|定稿|改[成为到在]|调整后|以哪.{0,3}为准", term))
        self.comparison = bool(re.search(r"分别|各自|对比|比较|与.+有何|和.+各|两(?:处|地|边|个|项)", term))
        self.cross_scope = self.comparison and bool(re.search(r"和|与|跟|及|、|两地|两边|两处", term))
        self.multiple = self.comparison or bool(re.search(
            r"以及|另外|同时|[，,].{0,12}(?:又|还|再)|从.{1,30}(?:到|改|变)|前后|"
            r"(?:哪|几|何|谁|多少|什么|为何|怎么).+[，,、；？].*(?:哪|几|何|谁|多少|什么|为何|怎么)", term))

    def support(self, title, excerpt):
        # A punctuation break inside a phrase should not make a weaker
        # namesake look as if it alone supports a discriminating bigram.
        joined = re.sub(r"[，、：,: \t]", "", excerpt)
        return frozenset(p for p in self.terms if p in title or p in joined)

    def context(self, supports, leading):
        """Find a repeated multi-character qualifier, not a single shared bigram."""
        repeated = {}
        for i, left in enumerate(self.terms[:-1]):
            right = self.terms[i + 1]
            if left[-1] != right[0] or left not in leading or right not in leading:
                continue
            pair = frozenset((left, right))
            docs = tuple(j for j, terms in enumerate(supports) if pair <= terms)
            if len(docs) >= 2:
                repeated.setdefault(docs, set()).update(pair)
        if not repeated:
            return set()
        # Keep the qualifying prefix as well when a broader topic is shared
        # by similar names (two locations offering the same course, for example).
        common = max(repeated.items(), key=lambda item: (len(item[0]), len(item[1])))[1]
        first = next(iter(repeated.values()))
        return common | first if self.terms[0] in first else common

    def locate(self, text, title=""):
        positions = []
        for code in self.codes:
            match = code.search(text)
            if match is None:
                return None
            positions.append(match.span())
        matched_name = False
        for name in self.names:
            if match := name.search(text):
                positions.append(match.span())
            elif not name.search(title):
                if self.cross_scope:
                    continue
                return None
            matched_name = True
        if self.names and not matched_name:
            return None
        hits = [(i, i + 2) for pair in self.terms if (i := text.find(pair)) >= 0]
        if not hits and not positions:
            return None
        # A heading can disambiguate a real body hit. It cannot supply the
        # only match, satisfy a missing identifier or move a quote's offsets.
        extra = min(2, sum(p in title and p not in text for p in self.terms)) if title else 0
        minimum = min(len(self.terms), 1 if self.codes or self.names or extra else 2) + len(positions)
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
        return (score + 0.8 * extra) / (1 + len(self.terms) + len(self.codes) + len(self.names)), start, end


_ENGLISH_QUESTION = re.compile(
    r"^\s*(?:who|whose|where|when|which|what|why|how)\b|[?？]\s*$", re.I)
_FUNCTION_WORDS = frozenset("""
    a an the and as at by for from in into of on or to with about
    am are be been being can could did do does had has have is may might
    must shall should was were will would i it he she we you they us me
    my our their this that those these there please tell find show remind
    who whose where when which what why how much many
""".split())


class EnglishQuestion:
    """Use whole English words and exact codes in a single, visible body passage."""

    def __init__(self, term):
        words = dict.fromkeys(w.lower() for w in _ID.findall(term))
        self.codes = frozenset(w for w in words if any(c.isdigit() for c in w))
        self.terms = tuple(w for w in words if len(w) > 1 and w not in _FUNCTION_WORDS
                           and w not in self.codes)[:24]
        self.names = {w.lower() for w in _ID.findall(term) if w[0].isupper() and w.lower() in self.terms}
        tokens = "|".join(map(re.escape, (*self.terms, *sorted(self.codes))))
        self.pattern = re.compile(r"(?<![a-z0-9_-])(?:" + tokens + r")(?![a-z0-9_-])", re.I) if tokens else None
        self.history = bool(words.keys() & {"original", "originally", "previous", "initial", "earliest", "draft"})
        self.current = not self.history and bool(words.keys() & {"current", "latest", "final", "now"})
        self.comparison = bool(words.keys() & {"compare", "versus", "both", "differences"})
        self.cross_scope = self.comparison
        self.multiple = self.comparison or "and" in words

    def support(self, title, excerpt):
        if not self.pattern:
            return frozenset()
        return frozenset(m[0].lower() for part in (title, excerpt) for m in self.pattern.finditer(part))

    def context(self, supports, leading):
        # Retain a repeated proper name as a qualifier across complementary excerpts.
        names = self.names & leading
        return names if names and sum(names <= hit for hit in supports) >= 2 else set()

    def locate(self, text, title=""):
        if not self.pattern:
            return None
        headings = self.support(title, "") - self.codes
        matches = {}
        best = None
        for match in self.pattern.finditer(text):
            # Update the latest occurrence of each term. A distant mention
            # must not mask a second occurrence next to the actual evidence.
            end = match.end()
            matches[match[0].lower()] = match.start()
            nearby = {key: pos for key, pos in matches.items() if end - pos <= 180}
            if not self.codes <= nearby.keys():
                continue
            body = nearby.keys() - self.codes
            extra = min(2, len(headings - body))
            if len(body) < min(len(self.terms), 1 if self.codes or extra else 2):
                continue
            start = min(nearby.values())
            score = (len(nearby) + 0.8 * extra) / (1 + len(self.terms) + len(self.codes))
            if best is None or (score, start - end) > (best[0], best[1] - best[2]):
                best = score, start, end
        return best


class PassageQuery:
    """Locate the actual scalars to quote. Never rewrite indexed text or identifiers."""

    def __init__(self, term):
        self.term = term
        self.words = tuple(dict.fromkeys(term.split()))
        self.cues = tuple(map(_cue, self.words))
        self.phrase = _cue(term)
        self.question = None
        if _HAN.search(term):
            if _QUESTION.search(term):
                self.question = QuestionTerms(term)
        elif _ENGLISH_QUESTION.search(term) and _ID.search(term):
            self.question = EnglishQuestion(term)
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


def passage_hits(query, entries, limit, rank=None, recent=0):
    """Stream already scoped sources. Allocate handles only for the retained page."""
    recent = min(recent, limit)
    latest = []

    def matches():
        for item, version, reading, original in entries:
            for raw, source in ((False, reading), (True, original)):
                if source is None:
                    continue
                title = source.title if raw else ""
                found = {i: loc for i, text in enumerate(source.parts)
                         if (loc := query.locate(text, title))}
                if found:
                    strength = max(loc[0] for loc in found.values())
                    priority = rank(item, found if raw else None, strength) if rank else 0
                    when = -source.at.timestamp()
                    order = -strength, -priority, when, source.order
                    record = order, item, version, raw, found
                    # Keep a dated page in the same pass. A new correction may
                    # be one line even when older discussions are extensive.
                    if recent and (len(latest) < recent or when <= latest[-1][0]):
                        insort(latest, (when, source.order, item, record))
                        if len(latest) > recent:
                            latest.pop()
                    yield record
                    break

    ranked = nsmallest(limit, matches())
    if latest:
        reserved = {item: record for _, _, item, record in latest}
        for record in ranked:
            if len(reserved) >= limit:
                break
            _, item, *_ = record
            reserved[item] = record
        ranked = sorted(reserved.values())
    hits = []
    for _, item, version, raw, found in ranked:
        head, *rest = sorted(found, key=lambda i: -found[i][0])
        hits.append(_Hit(item, version, raw, head, tuple(rest), token_hex(16), locations=found))
    return hits


def raw_matches(query, documents, limit, rank=None):
    """Borrow current window references without rebuilding a second catalog."""
    entries = ((doc["item"], doc["version"], None,
                _Source(doc["at"], tuple(doc["chunks"]), doc["order"], doc.get("title", "")))
               for doc in documents)
    return passage_hits(query, entries, limit, rank)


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

    def context(self, term, *, allowed, limit, readings=True, vectors=False, executor=None,
                query=None, rank=None, recent=0):
        if query and (query.question or rank):
            entries = ((k, version, reading if readings else None, original)
                       for k, (rev, version, reading, original) in self._entries.items()
                       if k in allowed and allowed[k] == rev)
            return passage_hits(query, entries, limit, rank, recent)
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
                                if (query.locate(text) if query else all(cue.search(text) for cue in cues)))
                if indices:
                    hit = _Hit(item, version, raw, indices[0], indices[1:], token_hex(16))
                    matches.append((-source.at.timestamp(), source.order, item, hit))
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
