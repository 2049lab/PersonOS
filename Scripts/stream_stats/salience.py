"""Compare candidate terms to the observed corpus without a lexical exclusion list."""
from __future__ import annotations

import itertools
import math
import re
from bisect import bisect_left
from collections import Counter, defaultdict
from functools import lru_cache
from statistics import median

if __package__:
    from .clusters import overlap
else:
    from clusters import overlap


RULES = dict(min_unique=12, min_syntax_rows=6, min_peers=10, max_peers=60, frequency_factor=2, min_shared=3,
             min_lift=2, max_per_row=60, max_contexts=5, max_generic_quantile=.50)


@lru_cache(maxsize=4096)
def _pattern(word):
    needle = re.escape(word)
    if word.isascii():
        needle = r"(?<![a-z0-9_])" + needle + r"(?![a-z0-9_])"
    return re.compile(needle)


def form(word, text):
    """Record first occurrence position. Neither expand abbreviations nor impute intent."""
    if text == word:
        return "alone"
    pos = _pattern(word).search(text)
    if not pos:
        return "other"
    left, right = text[:pos.start()], text[pos.end():]
    if left.endswith(".") and len(left)>1 and left[-2].isalnum():
        return "suffix"
    if left.endswith(("'",'"')) and re.match(r"""^["']\s*:""", right):
        return "field"
    return "first" if not left else "other"


def _edges(index, strata, counts):
    """Model independence separately within each order of magnitude of message length."""
    weights = {k:{s:v/len(strata[s]) for s,v in per.items()} for k,per in counts.items()}
    links = defaultdict(list)
    for (a,b), shared in index.items():
        if len(shared) < RULES["min_shared"]:
            continue
        expected = math.fsum(n * weights[b].get(s,0) for s,n in counts[a].items())
        if (len(shared) < RULES["min_lift"]*expected
                or len(shared)-expected < 2*math.sqrt(expected)):
            continue
        links[a].append((b,shared))
        links[b].append((a,shared))
    return links


def _kl(dist, n, background, total):
    """Return group divergence in bits, with matched foreground and background weights."""
    if not n:
        return None
    return max(0, math.fsum(c/n * math.log2((c/n) / (background[u]/total))
                            for u, c in dist.items()))


def fit(own, words, hits):
    groups = Counter(room for _,room,_ in own)
    by_group, positions, counts = defaultdict(Counter), defaultdict(Counter), defaultdict(Counter)
    usable, usable_by_group, group_rows = Counter(), defaultdict(Counter), Counter()
    pairs = defaultdict(list)
    strata = defaultdict(set)
    unique = skipped = 0
    # Stable summation order. A repeated text never belongs only to the first room seen.
    ordered = sorted(own, key=lambda item: item[2])
    for text, rows in itertools.groupby(ordered, key=lambda item: item[2]):
        unique += 1
        rooms = Counter(room for _, room, _ in rows)
        copies = sum(rooms.values())
        keys = sorted(hits(text,words))
        for w in keys:
            by_group[w].update(rooms)
            positions[w][form(w,text)] += copies
        if len(keys) > RULES["max_per_row"]:
            skipped += 1
            continue
        # One vote per usable text, split equally between its distinct rooms.
        weights = dict.fromkeys(rooms, 1 / len(rooms))
        usable.update(weights)
        group_rows.update(rooms.keys())
        k = len(text).bit_length()
        row = unique
        strata[k].add(row)
        for w in keys:
            counts[w][k] += 1
            usable_by_group[w].update(weights)
        for a,b in itertools.combinations(keys,2):
            if not overlap(a,b):
                pairs[a,b].append(row)
    links = _edges(pairs,strata,counts)
    for w,info in words.items():
        n = info["n"]
        # The background is weighted by the actual number of records in each room.
        dist = by_group[w]
        kl = _kl(dist, n, groups, len(own))
        contexts = sorted(links[w],key=lambda t:(-len(t[1]),t[0]))
        linked = len({row for _,shared in contexts for row in shared})
        support = sum(counts[w].values())
        shape = dict(positions[w])
        syntax = shape.get("field",0)+shape.get("suffix",0)
        info["signal"] = dict(
            idf=math.log((len(groups)+1)/(len(dist)+1)), kl=kl,
            support_kl=_kl(usable_by_group[w], support, usable, unique-skipped),
            support=support, linked=linked, share=linked/support if support else None,
            syntax=syntax, forms=shape,
            partners=[dict(word=t,n=len(rows)) for t,rows in contexts[:RULES["max_contexts"]]],
        )
    # With one row per group, concentration would just restate inverse frequency.
    calibrate(words, len(usable), singleton=max(group_rows.values(), default=0) <= 1)
    return dict(unique=unique, skipped=skipped)


def calibrate(words, groups, *, singleton=False):
    population = []
    for w, item in words.items():
        row = item["signal"]
        row.update(state="不足", peers=0, pct=None, typical=None)
        if item["n"] >= RULES["min_syntax_rows"] and row["syntax"] * 2 > item["n"]:
            row["state"] = "结构"
        elif row["support"] >= RULES["min_unique"]:
            population.append((row["support"], w))
    if groups < 3 or singleton:
        return
    # Equal-frequency ties must use the same reference set, regardless of alphabetical order.
    population.sort()
    sizes = [n for n,_ in population]
    for n, w in population:
        row = words[w]["signal"]
        i = bisect_left(sizes, n/RULES["frequency_factor"])
        neighbors = [(abs(math.log(m/n)), t) for m,t in population[i:]
                     if m <= n*RULES["frequency_factor"] and w != t]
        neighbors.sort()
        if len(neighbors)>RULES["max_peers"]:
            cut = neighbors[RULES["max_peers"]-1][0]
            neighbors = [p for p in neighbors if p[0]<=cut]
        peers = [words[t]["signal"] for _,t in neighbors]
        row["peers"] = len(peers)
        if len(peers) < RULES["min_peers"]:
            continue
        kl = row["support_kl"]
        pct = sum((p["support_kl"]<kl)+.5*(p["support_kl"]==kl) for p in peers)/len(peers)
        typical = median(p["share"] for p in peers)
        row.update(pct=pct,typical=typical,state="保留")
        if pct <= RULES["max_generic_quantile"] and row["share"] <= typical:
            row["state"]="背景候选"



def order_terms(words):
    """Display priority only. A missing dictionary entry never penalizes an unfamiliar name."""
    known = sorted(w["nlp"]["idf"] for w in words.values()
                   if w.get("kind") != "固定字串" and (w.get("nlp") or {}).get("idf"))
    cap = known[math.ceil(.75 * len(known))-1] if known else 1
    for w in words.values():
        idf = (w.get("nlp") or {}).get("idf") or cap
        pct = w.get("signal", {}).get("pct")
        concentration = 1 if pct is None else .5 + pct
        w["specificity"] = math.log1p(w["n"]) * min(idf, cap) * concentration
    return cap
