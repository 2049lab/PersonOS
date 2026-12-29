"""Exact message reuse and bounded character overlap. Results contain counts only."""
from __future__ import annotations

import hashlib
import heapq
import zlib
from collections import defaultdict
from datetime import datetime
from functools import lru_cache
from zoneinfo import ZoneInfo

BINS = ("1–5", "6–19", "20–79", "80+")
LIMIT, CHARS, WIDTH = 5000, 512, 4
FULL, ANCHORS, BUCKET = 160, 4, 16
NUM, DEN = 4, 5
THRESHOLD = NUM / DEN
_popcount = getattr(int, "bit_count", lambda x: bin(x).count("1"))


def _near(unique):
    """Hash-order sampling and blocking. Verify every possible hit against uncompressed shingles."""
    long = [s for s in unique if len(s) >= 20]
    selected = heapq.nsmallest(LIMIT, long, key=lambda s: (hashlib.sha256(s.encode()).digest(), s))
    n = len(selected)
    possible = n * (n - 1) // 2
    index = defaultdict(list)
    matched = set()
    count = compared = pruned = 0
    fingerprints = []

    @lru_cache(maxsize=256)
    def grams(i):
        sample = selected[i][:CHARS]
        return frozenset(sample[p:p + WIDTH] for p in range(len(sample) - WIDTH + 1))

    try:
        for i in range(n):
            current = grams(i)
            if n <= FULL:
                candidates = range(i)
            else:
                # Older hash-order neighbors in a large posting list are deliberately skipped.
                hashes = {zlib.crc32(g.encode()) for g in current}
                anchors = heapq.nsmallest(ANCHORS, hashes)
                bits = 0
                for h in hashes:
                    bits |= 1 << (h & 1023)
                fingerprints.append((bits, len(current)))
                candidates = {j for key in anchors for j in index[key]}
                for key in anchors:
                    bucket = index[key]
                    bucket.append(i)
                    if len(bucket) > BUCKET:
                        bucket.pop(0)
            for j in candidates:
                compared += 1
                if n > FULL:
                    # Each differing bit proves at least one distinct shingle. For J >= p/q,
                    # the symmetric difference is at most (q-p)/(q+p) times the sum of sizes.
                    prior, size = fingerprints[j]
                    if _popcount(bits ^ prior) * (DEN + NUM) > (len(current) + size) * (DEN - NUM):
                        pruned += 1
                        continue
                other = grams(j)
                shared = len(current & other)
                if shared * DEN >= (len(current) + len(other) - shared) * NUM:
                    count += 1
                    matched.update((i, j))
    finally:
        grams.cache_clear()
    return dict(eligible=len(long), selected=n, possible=possible, compared=compared, count=count,
                matched=len(matched), truncated=sum(len(s) > CHARS for s in selected),
                threshold=THRESHOLD, limit=LIMIT, chars=CHARS, shingle=WIDTH,
                full_limit=FULL, anchors=ANCHORS, bucket=BUCKET, pruned=pruned)


def _summary(n, distinct):
    return dict(n=n, unique=distinct, repeats=n-distinct, rate=(n-distinct)/n if n else None)


def mine(events):
    """One occurrence per included nonempty message. Cross-scope counts count unique texts."""
    if __package__:
        from .measure import normalize
    else:
        from measure import normalize

    zone = ZoneInfo("Asia/Shanghai")
    first, repeated, days, rooms = {}, set(), set(), set()
    total, distinct = [0] * 4, [0] * 4
    for at, room, raw, mine in events:
        if type(mine) is not bool:
            raise ValueError("Expected explicit owner flag")
        if not mine:
            continue
        text = normalize(raw)
        if not text:
            continue
        if not room:
            raise ValueError("Expected a conversation key")
        day = datetime.fromtimestamp(at, zone).date()
        length = len(text)
        band = 0 if length < 6 else 1 if length < 20 else 2 if length < 80 else 3
        total[band] += 1
        if text not in first:
            first[text] = (day, room)
            distinct[band] += 1
        else:
            repeated.add(text)
            prior_day, prior_room = first[text]
            if prior_day != day:
                days.add(text)
            if prior_room != room:
                rooms.add(text)
    bins = [dict(label=label, **_summary(total[i], distinct[i])) for i, label in enumerate(BINS)]
    return dict(**_summary(sum(total), len(first)), repeated=len(repeated), cross_days=len(days),
                cross_rooms=len(rooms), bins=bins, near=_near(first))
