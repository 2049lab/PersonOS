"""Find recurring subjects and select a bounded sample. See docs/discovery.md."""

from __future__ import annotations

import hashlib
import math
import re
import unicodedata
from collections import Counter, defaultdict, deque
from dataclasses import dataclass
from datetime import date
from itertools import combinations
from typing import Iterable

_WORD = re.compile(r"(?<![a-z0-9_])[a-z][a-z0-9_-]{1,27}(?![a-z0-9_])")
_CJK = re.compile(r"[一-鿿]+")
_NAME = re.compile(r"[「《“]([^」》”\n]{2,22})[」》”]")
_HINT = re.compile(r"[a-z0-9一-鿿_-]{2,28}")
_SKIP = frozenset(
    """
the an to of for we that it into with my am want this is do and are can in was on from
so have not about then what how our your was just some will you has me one would could
这个 我们 那个 怎么 一下 现在 可以 是不 不是 么样 但是 一些 一个 我想 目前 还有
没有 觉得 他们 时候 真的 然后 其实 应该 就是 好像 有点 还是 这样 为什么 一起 需要
因为 所以 自己 你的 我的 什么 可能 我们 这次 之前 之后 怎么 这里 已经 那些 也是
""".split()
)
_AIM = re.compile(
    r"我的(?:长期|阶段|年度)?目标|我(?:一直|今年|本周|决定)?(?:希望|计划|打算|准备|想要|想学|想让|想做)"
    r"|目标是|为了|现阶段目标|\b(?:my goal|i (?:want to|hope to|plan to|intend to))\b"
)
_CHANGE = re.compile(
    r"暂[停缓]|放弃|改成|改为|先不做|取消|不再|失败|仍然|换成|推翻|重启|放下|没能|未能"
    r"|\b(?:paused?|stopped|gave up|switched|cancelled|abandoned|failed|instead)\b"
)


@dataclass(frozen=True)
class Sample:
    """A versioned reference supplied by one authorized, single-owner snapshot."""

    ref: str
    day: str
    thread: str
    text: str
    terms: tuple[str, ...] = ()
    priority: int = 0
    eligible: bool = True

    def __post_init__(self):
        if not all(
            isinstance(s, str) and s.strip() for s in (self.ref, self.thread, self.text)
        ):
            raise ValueError("Expected a reference, thread and passage")
        if (
            not isinstance(self.day, str)
            or date.fromisoformat(self.day).isoformat() != self.day
        ):
            raise ValueError("Expected a local ISO day")
        if (
            type(self.eligible) is not bool
            or type(self.priority) is not int
            or self.priority < 0
        ):
            raise ValueError("Invalid eligibility or priority")
        if not isinstance(self.terms, tuple) or not all(isinstance(w, str) for w in self.terms):
            raise ValueError("Expected a tuple of term hints")


def _normal(text):
    return " ".join(unicodedata.normalize("NFKC", text).casefold().split())


def _words(row, text):
    hints = {_normal(s) for s in row.terms if 2 <= len(s) <= 28}
    terms = {w for w in hints if _HINT.fullmatch(w) and w in text}
    terms.update(w for w in _NAME.findall(text) if _HINT.fullmatch(w))
    terms.update(_WORD.findall(text))
    if not any(_CJK.search(w) for w in terms):
        for phrase in _CJK.findall(text):
            terms.update(
                phrase[i : i + 2] for i in range(len(phrase) - 1) if phrase[i] != phrase[i + 1]
            )
    return tuple(sorted(terms - _SKIP, key=lambda w: (-len(w), w))[:32])


def _prepare(samples):
    refs = {}
    for row in samples:
        if refs.setdefault(row.ref, row) != row:
            raise ValueError("Ambiguous reference version")
    seen = set()
    entries = []
    for row in sorted(refs.values(), key=lambda s: (s.day, not s.eligible, -s.priority, s.ref)):
        text = _normal(row.text)
        if (row.day, text) in seen:
            continue
        seen.add((row.day, text))
        entries.append((row, text, _words(row, text)))
    return entries


def _counts(entries):
    posts = defaultdict(list)
    months = Counter()
    for i, (row, _, words) in enumerate(entries):
        months[row.day[:7]] += 1
        for term in words:
            posts[term].append(i)
    stats = []
    for term, ids in posts.items():
        if len(ids) < 2:
            continue
        days = Counter(entries[i][0].day for i in ids)
        if len(days) < 2:
            continue
        threads = Counter(entries[i][0].thread for i in ids)
        hist = Counter(entries[i][0].day[:7] for i in ids)
        stats.append(
            dict(
                term=term,
                messages=len(ids),
                days=len(days),
                threads=len(threads),
                peak_thread=max(threads.values()),
                first=min(days),
                last=max(days),
                months=dict(hist),
                score=round(len(days) * math.log2(1 + len(threads)), 4),
            )
        )
    return sorted(stats, key=lambda t: (-t["score"], -t["messages"], t["term"])), months


def _rising(stats, months, limit):
    if len(months) < 2:
        return []
    now = max(months)
    n = months[now]
    past = sum(months.values()) - n
    result = []
    for t in stats:
        a = t["months"].get(now, 0)
        b = t["messages"] - a
        if a < 2 or a * past <= b * n:
            continue
        # Shrink changes from sparse months toward zero.
        pooled = (a + b + 1) / (n + past + 2)
        shift = (a / n - b / past) / math.sqrt(pooled * (1 - pooled) * (1 / n + 1 / past))
        result.append(dict(term=t["term"], month=now, hits=a, prior=b, score=round(shift, 4)))
    return sorted(result, key=lambda v: (-v["score"], v["term"]))[:limit]


def _links(entries, topics, limit):
    rank = {item["term"]: i for i, item in enumerate(topics)}
    support = {item["term"]: item["messages"] for item in topics}
    pairs = Counter()
    days = defaultdict(set)
    for row, _, words in entries:
        # Keep pair work bounded even on a very long input.
        strongest = sorted((w for w in words if w in rank), key=rank.get)[:10]
        for pair in combinations(strongest, 2):
            pairs[pair] += 1
            days[pair].add(row.day)
    result = []
    for (a, b), n in pairs.items():
        d = len(days[a, b])
        lift = n * len(entries) / (support[a] * support[b])
        if d >= 2 and lift > 1:
            result.append(dict(terms=[a, b], messages=n, days=d, lift=round(lift, 3)))
    return sorted(result, key=lambda p: (-p["days"], -p["lift"], p["terms"]))[:limit]


def _select(entries, topics, max_items, max_chars):
    support = {t["term"]: t["score"] for t in topics}
    strength = {}
    channels = defaultdict(list)
    for i, (row, text, words) in enumerate(entries):
        if not row.eligible or len(row.text) > max_chars:
            continue
        strength[i] = max((support.get(w, 0) for w in words), default=0)
        if _AIM.search(text):
            channels["intent"].append(i)
        if strength[i]:
            channels["recurring"].append(i)
        if _CHANGE.search(text):
            channels["change"].append(i)
        channels["explore"].append(i)

    def order(i):
        row = entries[i][0]
        return -row.priority, -strength[i], row.ref

    def spread(indices):
        groups = defaultdict(deque)
        for i in indices:
            groups[entries[i][0].thread].append(i)
        # Take one per thread before revisiting busy conversations.
        while groups:
            for key in list(groups):
                yield groups[key].popleft()
                if not groups[key]:
                    del groups[key]

    queues = []
    for kind in ("intent", "recurring", "change", "explore"):
        pool = channels[kind]
        if kind == "explore":
            pool.sort(key=lambda i: hashlib.sha256(entries[i][0].ref.encode()).digest())
        elif kind == "recurring":
            pool.sort(key=lambda i: (-strength[i], order(i)))
        else:
            pool.sort(key=order)
        queues.append((kind, iter(spread(pool))))
    used = 0
    picks = []
    seen = set()
    while len(picks) < max_items and used < max_chars:
        count = len(picks)
        for kind, queue in queues:
            if len(picks) >= max_items:
                break
            for i in queue:
                row, text, _ = entries[i]
                if text in seen or used + len(row.text) > max_chars:
                    continue
                seen.add(text)
                used += len(row.text)
                picks.append(dict(ref=row.ref, reason=kind))
                break
        if len(picks) == count:
            break
    return picks, used


def discover(
    samples: Iterable[Sample], *, limit: int = 40, max_items: int = 24, max_chars: int = 2400
) -> dict:
    """Return private descriptive aggregates and evidence references, never memory writes."""
    if any(type(n) is not int or n < 0 for n in (limit, max_items, max_chars)):
        raise ValueError("Expected non-negative integer budgets")
    entries = _prepare(samples)
    stats, months = _counts(entries)
    topics = stats[:limit]
    picks, used = _select(entries, topics, max_items, max_chars)
    return dict(
        passages=len(entries),
        months=dict(months),
        topics=topics,
        rising=_rising(stats, months, limit),
        links=_links(entries, topics, limit),
        picks=picks,
        characters=used,
    )
