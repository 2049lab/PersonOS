"""Deterministic, disjoint co-occurrence clusters for one stream. See docs/stream-stats.md."""

from __future__ import annotations

from collections import Counter, defaultdict
from fractions import Fraction
from itertools import combinations
from typing import Callable

MIN_PAIR = 3
MAX_TERMS_PER_EVENT = 60
MIN_JACCARD = Fraction(1, 10)
MIN_LIFT = 2
DISPLAY_TERMS = 10


def overlap(a: str, b: str) -> bool:
    """Containment or an overlapping Han suffix/prefix can come from one span."""
    if a in b or b in a:
        return True
    if a.isascii() or b.isascii():
        return False
    return any(a.endswith(b[:k]) or b.endswith(a[:k]) for k in range(1, min(len(a), len(b))))


def _graph(own, words, hits):
    vocab = {w: info for w, info in words.items() if info["kind"] != "固定字串"}
    if len(vocab) < 2:
        return {}, {}
    postings = defaultdict(set)
    support, pairs = Counter(), Counter()
    total = 0
    for i, (_, _, text) in enumerate(own):
        found = sorted(w for w, n in hits(text, vocab).items() if n > 0 and w in vocab)
        for w in found:
            postings[w].add(i)
        # Dense events count toward reported coverage, but leave the graph entirely.
        if len(found) > MAX_TERMS_PER_EVENT:
            continue
        total += 1
        support.update(found)
        pairs.update(combinations(found, 2))

    counts = ((a, b, n, support[a], support[b]) for (a, b), n in pairs.items())
    return _weighted_graph(counts, total), postings


def _weighted_graph(counts, total):
    """All margins and the lift denominator must use the same eligible records."""
    graph = defaultdict(dict)
    for a, b, common, na, nb in counts:
        if common < MIN_PAIR or common * total < MIN_LIFT * na * nb:
            continue
        weight = Fraction(common, na + nb - common)
        if weight < MIN_JACCARD or overlap(a, b):
            continue
        graph[a][b] = graph[b][a] = (weight, common)
    return graph


def _groups(graph):
    """Merge strongest edges first, requiring every cross-pair to qualify."""
    edges = sorted((-weight, -common, a, b) for a, adjacent in graph.items()
                   for b, (weight, common) in adjacent.items() if a < b)
    groups = {w: {w} for w in graph}
    for _, _, a, b in edges:
        left, right = groups[a], groups[b]
        if left is right:
            continue
        if len(left) < len(right):
            left, right = right, left
        if all(v in graph[w] for w in left for v in right):
            right.update(left)
            for w in left:
                groups[w] = right
    for w, group in groups.items():
        if len(group) > 1 and w == min(group):
            yield group


def _ranked_groups(graph):
    for group in _groups(graph):
        strength = {w: sum(graph[w][v][0] for v in group if v != w) for w in group}
        yield sorted(group, key=lambda w: (-strength[w], w))


def groups_from_pairs(pairs, total):
    """Return full memberships for eligible pair counts, without event postings."""
    counts = ((p["a"], p["b"], p["n"], p["na"], p["nb"]) for p in pairs)
    return _ranked_groups(_weighted_graph(counts, total))


def cluster(own: list[tuple[str, str, str]], words: dict, hits: Callable) -> list[dict]:
    """Rank members by total within-group Jaccard. Report the full event union."""
    if len(own) < MIN_PAIR or len(words) < 2:
        return []
    graph, postings = _graph(own, words, hits)
    out = []
    for terms in _ranked_groups(graph):
        events = set().union(*(postings[w] for w in terms))
        out.append(dict(terms=terms[:DISPLAY_TERMS], size=len(terms), n=len(events),
                        rooms=len({own[i][1] for i in events}), days=len({own[i][0] for i in events})))
    return sorted(out, key=lambda x: (-x["n"], -x["size"], x["terms"]))
