"""Propose scene boundaries from authorized, timestamped event summaries.

A boundary is a review candidate, never a claim about the owner. No I/O.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from math import log, sqrt
import re

MINUTE = 60_000


@dataclass(frozen=True)
class Event:
    key: str
    day: str
    start: int
    end: int
    recording: str
    text: str


def _terms(text: str) -> Counter:
    words = re.findall(r"[a-z]{2,}|[\u3400-\u9fff]+", text.lower())
    terms = Counter()
    for word in words:
        if word.isascii():
            terms[word] += 1
        else:
            terms.update(word[i:i+2] for i in range(len(word)-1))
    return terms


def _similarity(left: Counter, right: Counter, weights: dict[str, float]) -> float:
    def norm(counts):
        return sqrt(sum((n*weights[k])**2 for k, n in counts.items()))

    dot = sum(n*right[k]*weights[k]**2 for k, n in left.items())
    return dot / (norm(left)*norm(right) or 1)


def _partition(group: list[Event], target: int) -> list[list[Event]]:
    """Optimize continuity within one uninterrupted recording period."""
    features = [_terms(e.text) for e in group]
    counts = Counter(k for feature in features for k in feature)
    weights = {k: 1 + log((len(group)+1)/(n+1)) for k, n in counts.items()}
    best, parent = [0.0], [-1]
    covered = [group[0].start]
    strength = [0.0]
    for i, event in enumerate(group):
        if i:
            left = sum(features[max(0, i-7):i], Counter())
            right = sum(features[i:i+7], Counter())
            overlap = _similarity(left, right, weights)
            gap = (event.start-covered[-1])/MINUTE
            change = event.recording != group[i-1].recording
            strength.append(min(max(0, gap)/10, 1.3) + .22*change - 2.4*overlap
                            - (1.2 if gap < -.4 else 0))
        covered.append(max(covered[-1], event.end))
        # Duration is a soft prior. Simultaneous or duplicate recordings
        # should stay together. An input gap does not count as an activity.
        options = []
        for j in range(i,-1,-1):
            duration = (covered[i+1]-group[j].start)/MINUTE
            if duration > target * 2.6 and i>j and options:
                break
            penalty = .76 + ((duration-target)/target)**2
            options.append((best[j] + penalty - strength[j],j))
        score, cut = min(options)
        best.append(score)
        parent.append(cut)
    chunks, end = [], len(group)
    while end:
        start = parent[end]
        chunks.append(group[start:end])
        end = start
    return chunks[::-1]


def propose(events: list[Event], *, gap_minutes: int = 35, target_minutes: int = 32) -> list[list[Event]]:
    """Retain every ID once. Group by local day and union of covered intervals."""
    if gap_minutes <= 0 or target_minutes <= 0:
        raise ValueError("Positive time budgets are required")
    if len(set(e.key for e in events)) != len(events) or any(e.end < e.start for e in events):
        raise ValueError("Invalid or duplicate event")
    groups, current, covered = [], [], 0
    for event in sorted(events, key=lambda e: (e.start,e.end,e.key)):
        if current and (event.day != current[0].day or event.start-covered > gap_minutes*MINUTE):
            groups.extend(_partition(current,target_minutes))
            current = []
        covered = max(covered,event.end) if current else event.end
        current.append(event)
    if current:
        groups.extend(_partition(current,target_minutes))
    return groups
