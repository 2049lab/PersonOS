"""Rebuild a reviewed view from one aggregate snapshot, without reopening its sources."""
from __future__ import annotations

if __package__:
    from . import clusters, explore, measure
else:
    import clusters, explore, measure


def _clusters(words: dict, pairs: list[dict], sample: dict) -> list[dict]:
    if not pairs or "rows" not in sample:
        return []
    # The snapshot's dense rows remain excluded even if review removed some terms.
    eligible = sample["rows"] - sample.get("skipped", 0)
    result = []
    for terms in clusters.groups_from_pairs(pairs, eligible):
        row = dict(terms=terms, size=len(terms))
        for key, field in (("rooms", "byRoom"), ("days", "byDay")):
            if all(field in words[w] for w in terms):
                row[key] = len({k for w in terms for k in words[w][field]})
        result.append(row)
    # Margins and intersections alone cannot recover a general event union.
    if sample.get("skipped") == 0:
        duos = {tuple(row["terms"]): row for row in result if row["size"] == 2}
        for pair in pairs:
            if not duos:
                break
            key = tuple(sorted((pair["a"], pair["b"])))
            if key in duos:
                duos.pop(key)["n"] = pair["na"] + pair["nb"] - pair["n"]
    return sorted(result, key=lambda x: (-x["size"], -x.get("rooms", 0), -x.get("days", 0), x["terms"]))


def attach(sample: dict) -> None:
    """Add a separate graph. Unreviewed words stay eligible regardless of prior flags."""
    words = {w: v for w, v in sample.get("words", {}).items()
             if v.get("kind") != "固定字串" and (v.get("review") or {}).get("label") != "忽略"}
    pairs = [p for p in sample.get("pairs", []) if p["a"] in words and p["b"] in words]
    complete = all({"word", "n", "rooms", "days"} <= v.keys() for v in words.values())
    sample["kept_graph"] = dict(
        ranks=explore.rank_pairs(pairs),
        clusters=_clusters(words, pairs, sample),
        comparisons=measure.equal_counts(words) if complete else [],
    )
