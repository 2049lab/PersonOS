"""Optional dictionary-based checks on 2–5 Han character candidates.

Use distinct normalized inputs in SHA-256 order, one first occurrence per input.
Take up to 12 different local contexts per candidate. Deterministic work limits
replace a wall-clock cutoff, so machine load cannot change a label. The counts
describe sampled boundaries in this dictionary, not meaning or domain validity.
"""
from __future__ import annotations

import hashlib
import re
from bisect import bisect_right
from collections import Counter
from functools import lru_cache
from importlib import metadata
from tempfile import TemporaryDirectory

VERSION = "0.42.1"
RULES = dict(min_samples=4, max_samples=12, flank=24, dominance=.75, max_probes=96,
             max_chars=2_000_000)
_HAN = re.compile("[一-鿿]{2,5}")
# Operational POS groups only. Numerals, classifiers and ambiguous tags abstain.
_CONTENT = frozenset("n nr nrfg nrt ns nt nz v vd vi vn vq a ad an b i j l s t z".split())
_FUNCTION = frozenset("c d df p r rr rz u ud ug uj ul uv uz y".split())


@lru_cache(maxsize=1)
def _backend():
    """Keep only built-in dictionary resources alive across streams."""
    try:
        if metadata.version("jieba") != VERSION:
            return None
        import jieba
        import jieba.posseg
        from jieba.analyse import default_tfidf
    except ImportError:
        return None
    tokenizer = jieba.Tokenizer()
    with TemporaryDirectory() as folder:
        tokenizer.tmp_dir = folder
        tokenizer.initialize()
    return jieba.posseg.POSTokenizer(tokenizer), default_tfidf.idf_freq


def _state(samples, tags):
    """Require dominance among all sampled contexts, including unmatched ones."""
    if samples < RULES["min_samples"]:
        return "不足"
    cutoff = RULES["dominance"] * samples
    if samples - sum(tags.values()) >= cutoff:
        return "片段"
    for state, group in (("实词", _CONTENT), ("功能词", _FUNCTION)):
        if sum(n for tag, n in tags.items() if tag in group) >= cutoff:
            return state
    return "混合"


def _index(own):
    # Join with a non-Han separator for fast searches in C. Explicit offsets
    # keep contexts inside one input even when an input contains a newline.
    def order(text):
        return hashlib.sha256(text.encode()).digest(), text

    rows, starts, size = [], [], 0
    for text in sorted({text for _, _, text in own}, key=order):
        if size + len(text) > RULES["max_chars"]:
            break
        rows.append(text)
        starts.append(size)
        size += len(text) + 1
    starts.append(size)
    return "\n".join(rows), starts


def _contexts(text, starts, word):
    offset, flank = 0, RULES["flank"]
    seen = set()
    for _ in range(RULES["max_probes"]):
        i = text.find(word, offset)
        if i < 0:
            break
        end = bisect_right(starts, i)
        offset = starts[end]
        left = max(starts[end-1], i-flank)
        right = min(offset-1, i+len(word)+flank)
        key = text[left:right], i-left
        if key not in seen:
            seen.add(key)
            yield key
            if len(seen) >= RULES["max_samples"]:
                break


def annotate(own, words, hits) -> dict:
    """Attach per-term evidence and return coverage among eligible Chinese terms.

    matches counts exact single-token spans. tags counts the POS of those
    matches. A missing built-in IDF stays null. No IDF cutoff or stoplist is used.
    """
    terms = {w: info for w, info in words.items() if _HAN.fullmatch(w)}
    backend = _backend() if terms else None
    if backend:
        tokenizer, idfs = backend
        text, starts = _index(own)

    @lru_cache(maxsize=1024)
    def tokenize(window):
        found = hits(window, terms)
        tokens = {}
        start = 0
        for token in tokenizer.cut(window, HMM=False):
            if token.word in found:
                tokens[start, token.word] = token.flag
            start += len(token.word)
        return tokens

    states = Counter()
    try:
        for word, info in words.items():
            samples, tags, idf = 0, Counter(), None
            if backend and word in terms:
                idf = idfs.get(word)
                for window, start in _contexts(text, starts, word):
                    samples += 1
                    if tag := tokenize(window).get((start, word)):
                        tags[tag] += 1
            state = _state(samples, tags)
            info["nlp"] = dict(samples=samples, matches=sum(tags.values()), tags=dict(sorted(tags.items())),
                               state=state, idf=idf)
            if word in terms:
                states[state] += 1
    finally:
        tokenize.cache_clear()
    return dict(enabled=bool(backend), version=VERSION if backend else None, eligible=len(terms),
                checked=len(terms)-states["不足"], states=dict(sorted(states.items())))
