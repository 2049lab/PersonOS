"""Adjacency of observed messages. No sender identities, text or inferred replies."""
from __future__ import annotations

import math
from bisect import bisect_right
from collections import Counter, defaultdict
from statistics import median, quantiles


def _distribution(label, values):
    """Linear sample quantiles in seconds and left-closed bins."""
    bins = [0] * 6
    for gap in values:
        bins[bisect_right((10, 60, 300, 1800, 86400), gap)] += 1
    p50 = p90 = None
    if values:
        p50 = median(values)
        p90 = quantiles(values, n=10, method="inclusive")[8] if len(values) > 1 else values[0]
    return dict(label=label, n=len(values), p50=p50, p90=p90, bins=bins)


def summarize(sequences: dict) -> dict:
    """Each row is (UTC seconds, opaque room, sent flag). None flags are barriers.

    With an unplaced barrier no pair in that room can be certified. Ties at
    one-second resolution invalidate both incoming and outgoing adjacency.
    """
    gaps = {(False, True): [], (True, False): [], (True, True): [], (False, False): []}
    total = own = rooms = both = candidates = blocked = tied = unplaced = 0
    for rows in sequences.values():
        groups = defaultdict(list)
        for stamp, room, flag in rows:
            if room is None or room == "" or (flag is not None and type(flag) is not bool):
                raise ValueError("Invalid message sequence")
            groups[room].append((stamp, flag))
        for events in groups.values():
            n = sum(flag is not None for _, flag in events)
            if not n:
                continue
            sent = sum(flag is True for _, flag in events)
            total += n
            own += sent
            rooms += 1
            both += 0 < sent < n
            candidates += n - 1
            if any(t is None or not math.isfinite(t) for t, _ in events):
                unplaced += n - 1
                continue
            seconds = Counter(math.floor(t) for t, _ in events)
            previous = None
            barrier = False
            for t, flag in sorted(events, key=lambda e: e[0]):
                if flag is None:
                    barrier = True
                    continue
                if previous is not None:
                    start, direction = previous
                    if seconds[math.floor(start)] > 1 or seconds[math.floor(t)] > 1:
                        tied += 1
                    elif barrier:
                        blocked += 1
                    else:
                        gaps[direction, flag].append(round(t-start, 6))
                previous = (t, flag)
                barrier = False

    all_gaps = [x for values in gaps.values() for x in values]
    valid = len(all_gaps)
    incoming, outgoing, consecutive, received = map(len, gaps.values())
    tags = []

    def add(label, hits, denominator, rule, unit="对"):
        tags.append(dict(label=label, hits=hits, total=denominator, unit=unit, rule=rule))

    add("本人发出", own, total, "保留的文字消息中由本人发出", "条")
    add("收发交替", incoming+outgoing, valid, "同一会话内可确定相邻的两条消息一收一发")
    add("本人连发", consecutive, valid, "同一会话内可确定相邻的两条消息均由本人发出")
    add("有收有发", both, rooms, "保留消息的会话中收发各至少一条", "个会话")
    add("收后发", incoming, incoming+received, "以收到消息开始的有效相邻对中，下一条由本人发出")
    add("发后收", outgoing, outgoing+consecutive, "以本人发出开始的有效相邻对中，下一条为收到的消息")
    distributions = [_distribution("全部", all_gaps)]
    distributions.extend(_distribution(label, values) for label, values in
                         zip(("收→发", "发→收", "发→发", "收→收"), gaps.values()))
    return dict(tags=tags, candidates=candidates, blocked=blocked, tied=tied,
                unplaced=unplaced, valid=valid, gaps=distributions)
