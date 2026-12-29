"""Source-local graph and time measures. No event text is serialized here."""
from __future__ import annotations

import math
from collections import Counter, defaultdict
from datetime import date, timedelta
from functools import lru_cache

RULES = dict(damping=0.85, iterations=60, min_week_rows=30, min_week_days=3,
             min_week_hits=4, min_other_weeks=2, min_other_rows=60, local_limit=80)


@lru_cache(maxsize=8192)
def monday(day):
    d = date.fromisoformat(day)
    return (d - timedelta(days=d.weekday())).isoformat()


def graph_rank(words, pairs):
    """Run weighted TextRank on non-filler terms with at least one co-occurrence edge."""
    return rank_pairs(pair for pair in pairs
                      if not words[pair["a"]]["common"] and not words[pair["b"]]["common"])


def rank_pairs(pairs):
    """Rank an already selected edge set without applying any additional word filter."""
    graph = defaultdict(dict)
    for pair in pairs:
        a, b = pair["a"], pair["b"]
        weight = pair["n"] / math.sqrt(pair["na"] * pair["nb"])
        graph[a][b] = graph[b][a] = weight
    n = len(graph)
    if not n:
        return {}
    inbound = defaultdict(list)
    for a in sorted(graph):
        total = math.fsum(graph[a].values())
        for b, weight in graph[a].items():
            inbound[b].append((a, weight / total))
    ranks = dict.fromkeys(inbound, 1/n)
    d = RULES["damping"]
    for _ in range(RULES["iterations"]):
        nxt = {b: (1-d)/n + d * math.fsum(ranks[a] * w for a, w in edges)
               for b, edges in inbound.items()}
        if max(abs(nxt[a]-ranks[a]) for a in ranks) < 1e-12:
            return nxt
        ranks = nxt
    return ranks


def peak(weekly, dates, n, total):
    """Descriptive 2x2 likelihood ratio. No causal or significance claim after choosing a peak."""
    if len(weekly) < RULES["min_other_weeks"] + 1:
        return None
    hits = Counter()
    for day, count in dates.items():
        hits[monday(day)] += count
    best = None
    for start, h in sorted(hits.items()):
        window = weekly[start]
        m = window["n"]
        rest = total - m
        if (h < RULES["min_week_hits"] or m < RULES["min_week_rows"] or window["days"] < RULES["min_week_days"]
                or rest < RULES["min_other_rows"] or h*rest <= (n-h)*m):
            continue
        cells = ((h,m,n), (m-h,m,total-n), (n-h,rest,n), (rest-n+h,rest,total-n))
        g = 2 * math.fsum(x*math.log(x*total/(row*col)) for x,row,col in cells if x)
        if best is None or g > best["g"]:
            best = {"from":start, "hits":h, "total":m, "other":n-h, "outside":rest, "g":g}
    return best


def enrich(words, pairs, dates, *, dated):
    """Derived values share the exact event population used by the term table."""
    ranks = graph_rank(words, pairs)
    weeks = {}
    for day, n in sorted(dates.items()):
        start = monday(day)
        row = weeks.setdefault(start, dict(start=start, n=0, days=0))
        row["n"] += n
        row["days"] += 1
    total = sum(dates.values())
    for k, term in words.items():
        term["rank"] = ranks.get(k)
        term["burst"] = peak(weeks, term["byDay"], term["n"], total) if dated else None
        term["diversity"] = -math.fsum((c/term["n"])*math.log2(c/term["n"]) for c in term["byRoom"].values())
    return list(weeks.values())
