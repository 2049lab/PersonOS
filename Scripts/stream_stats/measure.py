"""Descriptive features from one authorized stream of native events. See docs/stream-stats.md."""
from __future__ import annotations

import itertools
import math
import re
import statistics
import unicodedata
from collections import Counter, defaultdict
from datetime import datetime
from typing import Callable
from zoneinfo import ZoneInfo

if __package__:
    from . import explore, lexical_baseline, salience
    from .clusters import cluster, overlap
else:
    import explore, lexical_baseline, salience
    from clusters import cluster, overlap

# Frozen v3 comparator only. Never use this list to select new candidates.
FILLER = frozenset("""
and are as at be by can for have if in is it no of ok
on or that the this to want was what will with you 一下 一个 一个是 一些
一起 不是 东西 主要 之前 之后 也是 事情 什么 什么的 今天 他们 他说 但是 你们 你说
其实 出来 刚刚 可以 可以的话 可能 后来 因为 基本 大家 好像 好多 好的 如果 对于 对吧
就是 就是说 已经 应该 当然 怎么 怎么样 想要 感觉 我们 我们的 我想 我觉得 或者 所以 整个
时候 明天 是否 最近 有个 有些 有点 比如 比如说 比较 没有 然后 现在 直接 看到 看看
真的 知道 确实 能不能 能够 自己 觉得 还是 还有 这个 这个东西 这个时候 这么 这些 这样 这种
这边 那个 那么 那些 那种 里面 需要 非常
""".split())

VERSION = "4.5"
RULES = dict(salience=salience.RULES, explore=explore.RULES, min_occurrences=6, min_units=3, min_dates=3, min_pmi=4, min_boundary=2,
             max_automatic=450, min_pair=3, min_equal=6, max_terms_per_event=60)
HAN = re.compile("[一-鿿]+")
ENGLISH = re.compile(r"(?<![a-z0-9_])[a-z]{2,16}(?![a-z0-9_])")
LITERALS = "我觉得 我想 我希望 我决定 我打算 我准备 我以前 我一直 我发现 我不想 我喜欢 我不喜欢 其实 我感觉 我自己 自己 如果 因为 所以 但是 后来 之前 现在 当时 以前 为什么 怎么 我们".split()
Event = tuple[float, str, str, bool]


def normalize(text: str) -> str:
    return " ".join(unicodedata.normalize("NFKC", text).casefold().split())


def entropy(counts: Counter) -> float:
    n = sum(counts.values())
    return -sum((x / n) * math.log2(x / n) for x in counts.values())


def strings(text: str):
    for line in HAN.findall(text):
        for i in range(len(line)):
            for j in range(i + 2, min(i + 5, len(line)) + 1):
                yield line[i:j], line[i - 1] if i else "^", line[j] if j < len(line) else "$"


def discover(own: list[tuple[str, str, str]]) -> dict:
    """Find compact Han strings with varied neighbors and whole English tokens."""
    counts, latin = Counter(), Counter()
    size = 0
    for _, _, text in own:
        latin.update(ENGLISH.findall(text))
        for line in HAN.findall(text):
            size += len(line)
            counts.update(line)
        counts.update(w for w, _, _ in strings(text))
    candidates = {}
    for w, n in counts.items():
        if len(w) < 2 or n < RULES["min_occurrences"]:
            continue
        pmi = min(math.log2(n * size / counts[w[:j]] / counts[w[j:]]) for j in range(1, len(w)))
        if pmi >= RULES["min_pmi"]:
            candidates[w] = pmi
    left, right = defaultdict(Counter), defaultdict(Counter)
    for _, _, text in own:
        for w, a, b in strings(text):
            if w in candidates:
                left[w][a] += 1
                right[w][b] += 1
    result = {}
    for w, pmi in candidates.items():
        boundary = min(entropy(left[w]), entropy(right[w]))
        if boundary >= RULES["min_boundary"]:
            result[w] = ("自动词串", pmi, boundary)
    for w, n in latin.items():
        if n >= RULES["min_occurrences"]:
            result[w] = ("英文整词", None, None)
    return result


def hits(text: str, vocab: dict) -> Counter:
    found = Counter(w for w, _, _ in strings(text) if w in vocab)
    found.update(w for w in ENGLISH.findall(text) if w in vocab)
    return found


def summarize_word(word, info, occurrences):
    dates = Counter(d for d, _, _ in occurrences)
    units = Counter(u for _, u, _ in occurrences)
    main = min(units, key=lambda k: (-units[k], k))
    n = len(occurrences)
    return dict(word=word, kind=info[0], pmi=info[1], boundary=info[2],
                freq=sum(c for _, _, c in occurrences), n=n, rooms=len(units), days=len(dates),
                first=min(dates), last=max(dates), peak=units[main], main=main, rest=n-units[main],
                effective=n*n/sum(x*x for x in units.values()), byRoom=units, byDay=dates)


def vocabulary(own, terms, document, single_meeting, inherited=()):
    vocab = discover(own)
    for term in inherited:
        vocab.setdefault(term, ("英文整词" if term.isascii() else "自动词串", None, None))
    for term in terms:
        if not re.fullmatch("[一-鿿]{2,5}|[a-z]{2,16}", term):
            raise ValueError("Expected 2–5 Han characters or 2–16 English letters")
        vocab[term] = ("观察词", None, None)
    for term in LITERALS:
        vocab[term] = ("固定字串", None, None)
    occurrences = defaultdict(list)
    unique = Counter()
    seen = set()
    for day, unit, text in own:
        matches = hits(text, vocab)
        if text not in seen:
            unique.update(matches.keys())
            seen.add(text)
        for w, n in matches.items():
            occurrences[w].append((day, unit, n))
    words, automatic, within, local = {}, [], [], []
    observed_parent = {}
    for w, values in occurrences.items():
        record = summarize_word(w, vocab[w], values)
        record["unique"] = unique[w]
        record["room_days"] = len({(d, u) for d, u, _ in values})
        if w in inherited:
            observed_parent[w] = record
        if w in LITERALS or w in terms:
            words[w] = record
        elif (record["n"] >= RULES["min_occurrences"] and record["rooms"] >= RULES["min_units"]
              and (document or record["days"] >= RULES["min_dates"])):
            automatic.append(record)
        elif single_meeting and record["n"] >= RULES["min_occurrences"]:
            within.append({key: record[key] for key in ("word", "n", "freq", "unique")})
        elif (not document and record["n"] >= RULES["min_occurrences"]
              and record["rooms"] < RULES["min_units"] and record["unique"] >= 3):
            local.append({key: record[key] for key in ("word", "n", "rooms", "days", "first", "last", "unique", "peak")})
    local.sort(key=lambda x: (-x["unique"], -x["n"], x["word"]))
    within.sort(key=lambda x: (-x["n"], -x["freq"], x["word"]))
    automatic.sort(key=lambda x: (-x["n"], -x["days"], x["word"]))
    words.update((r["word"], r) for r in automatic[:RULES["max_automatic"]])
    # A chat filter should change counts, not discard a name found in the parent scope.
    for w, row in observed_parent.items():
        if w not in words:
            words[w] = dict(row, inherited=True)
    local = [row for row in local if row["word"] not in words]
    return dict(sorted(words.items())), len(seen), within[:RULES["max_automatic"]], local[:explore.RULES["local_limit"]]


def cooccurrence(own, words):
    pairs, margins, skipped = Counter(), Counter(), 0
    for _, _, text in own:
        tokens = sorted(hits(text, words))
        if len(tokens) > RULES["max_terms_per_event"]:
            skipped += 1
            continue
        margins.update(tokens)
        for a, b in itertools.combinations(tokens, 2):
            if overlap(a, b):
                continue
            pairs[a, b] += 1
    result = [dict(a=a, b=b, n=n, na=margins[a], nb=margins[b])
              for (a, b), n in pairs.items() if n >= RULES["min_pair"]]
    result.sort(key=lambda x: (-x["n"], x["a"], x["b"]))
    return result, skipped


def equal_counts(words):
    """Return all exact-tie comparisons with differing breadth. No named exemplars."""
    buckets = defaultdict(list)
    for word in words.values():
        if word["n"] >= RULES["min_equal"]:
            buckets[word["n"]].append(word)
    out = []
    for n, group in buckets.items():
        group.sort(key=lambda w: (-w["rooms"], -w["days"], w["word"]))
        a, b = group[0], group[-1]
        if a["rooms"] > b["rooms"]:
            out.append(dict(a=a["word"], b=b["word"], n=n, gap=a["rooms"]-b["rooms"]))
    return sorted(out, key=lambda x: (-x["gap"], -x["n"], x["a"]))


def describe(events: list[Event], terms: list[str], contrast: Callable, document=False, zone=None, *, meeting=False, use_jieba=False, inherited=()) -> dict:
    tz = ZoneInfo(zone) if zone is not None else None
    heat = [[0]*24 for _ in range(7)]
    units, dates, own, peers = {}, Counter(), [], []
    group_events = defaultdict(list)
    for at, key, text, mine in sorted(events):
        if type(mine) is not bool or not key or not text.strip() or not math.isfinite(at):
            raise ValueError("Invalid event")
        clock = datetime.fromtimestamp(at, tz)
        day = clock.date().isoformat()
        value = normalize(text)
        if not value:
            continue
        if not mine:
            peers.append((day, key, value, False))
            continue
        unit = units.setdefault(key, f"U{len(units)+1:03d}")
        heat[clock.weekday()][clock.hour] += 1
        dates[day] += 1
        own.append((day, unit, value))
        group_events[unit].append((day, len(value)))
    words, distinct, within, local = vocabulary(own, terms, document, meeting and len(units) == 1, inherited)
    calibration = salience.fit(own, words, hits)
    lexical = lexical_baseline.annotate(own, words, hits) if use_jieba else None
    if use_jieba and lexical["eligible"] and not lexical["enabled"]:
        raise RuntimeError("Missing pinned version of jieba")
    for word, info in words.items():
        info["legacy"] = info["kind"] == "固定字串" or (word in FILLER and word not in terms)
        info["common"] = info["kind"] == "固定字串" or info["signal"]["state"] in ("背景候选", "结构")
    clusters = cluster(own, {w: v for w, v in words.items() if not v["common"]}, hits)
    if document:
        for v in words.values():
            v["idf"] = 1 + math.log((1 + len(own)) / (1 + v["n"]))
    pairs, skipped = cooccurrence(own, words)
    matched = None
    if own and peers:
        samples = ((unit, d[:7], True, hits(text, words)) for d, unit, text in own)
        others = ((units[key], d[:7], False, hits(text, words))
                  for d, key, text, _ in peers if key in units)
        matched = contrast(itertools.chain(samples, others), limit=len(words))
    groups = []
    for unit, rows in group_events.items():
        sizes = [n for _, n in rows]
        groups.append(dict(key=unit, n=len(rows), days=len({d for d, _ in rows}),
                           chars=sum(sizes), med=statistics.median(sizes), longest=max(sizes),
                           first=rows[0][0], last=rows[-1][0]))
    groups.sort(key=lambda x: (-x["n"], x["key"]))
    weeks = explore.enrich(words, pairs, dates, dated=not document)
    return dict(lexical=lexical, calibration=calibration, weeks=weeks, local=local, rows=len(own), distinct_rows=distinct, within=within, chars=sum(len(v) for _, _, v in own), days=dates,
                groups=groups, heat=heat, words=words, pairs=pairs, skipped=skipped,
                comparisons=[] if document else equal_counts({w: v for w, v in words.items() if not v["common"]}), matched=matched, clusters=clusters)
