"""Native transcript timing and dated media counts. No audio, assets or model calls."""

from __future__ import annotations

from collections import Counter
from datetime import date
from typing import Iterable
import unicodedata


def _quantiles(values: Iterable[float]) -> dict:
    """Linearly interpolate between the two neighboring ordered observations."""
    ordered = sorted(values)
    result = {}
    for p in (10, 25, 50, 75, 90):
        value = None
        if ordered:
            i, part = divmod((len(ordered) - 1) * p, 100)
            value = ordered[i]
            if part:
                value += (ordered[i + 1] - value) * part / 100
        result[f"p{p}"] = value
    return result


def _han(text: str) -> int:
    """Mirror the TiMem pure-Han segment criterion, including punctuation and spaces."""
    count = 0
    for char in text:
        if char.isspace() or unicodedata.category(char).startswith("P"):
            continue
        name = unicodedata.name(char, "")
        if char != "〇" and not name.startswith(("CJK UNIFIED IDEOGRAPH-", "CJK COMPATIBILITY IDEOGRAPH-")):
            return 0
        count += 1
    return count


def _rates(segments: list[tuple[str, int, int]]) -> dict:
    """Give each recording an anonymous rank by accepted duration, never a source key."""
    counts, lengths, chars = Counter(), Counter(), Counter()
    for key, ms, n in segments:
        counts[key] += 1
        lengths[key] += ms
        chars[key] += n
    total, han = sum(lengths.values()), sum(chars.values())
    eligible = len(segments) >= 10 and len(lengths) >= 2
    per_turn = [n * 60_000 / ms for _, ms, n in segments] if eligible else []
    rows = []
    for key in sorted(lengths, key=lambda k: (-lengths[k], -counts[k], -chars[k])):
        rest = len(segments) - counts[key] >= 10 and len(lengths) - 1 >= 2
        rows.append(dict(key=f"R{len(rows) + 1:03d}", turns=counts[key], seconds=lengths[key] / 1000,
                         rate=chars[key] * 60_000 / lengths[key],
                         without=(han - chars[key]) * 60_000 / (total - lengths[key]) if rest else None))
    return dict(rate_turns=len(segments), rate_recordings=len(rows), rate_seconds=total / 1000,
                han=han, rate=han * 60_000 / total if eligible else None,
                rates=_quantiles(per_turn), by_recording=rows)


def speech(samples: Iterable[tuple[str, int, int, str, bool]]) -> dict:
    """Read stats.speech_samples once. All visible intervals block overlap globally.

    Density uses the sum of observed transcript spans in recordings with retained
    owner turns. A gap requires two consecutive retained turns of one recording,
    with no intervening visible interval. These are timestamps, not acoustic silence.
    """
    intervals = sorted(samples, key=lambda row: row[1])
    spans, used = {}, set()
    durations, gaps, segments = [], [], []
    previous = None
    latest_end = confirmed = overlap = 0
    for i, (key, start, end, text, owner) in enumerate(intervals):
        if (not key or type(start) is not int or type(end) is not int or not 0 <= start < end
                or type(owner) is not bool):
            raise ValueError("Invalid native transcript interval")
        first, last = spans.get(key, (start, end))
        spans[key] = (first, max(last, end))
        blocked = start < latest_end or (i + 1 < len(intervals) and intervals[i + 1][1] < end)
        latest_end = max(end, latest_end)
        confirmed += owner
        overlap += owner and blocked
        if not owner or blocked:
            previous = None
            continue
        if previous and previous[0] == key:
            gaps.append(start - previous[1])
        previous = key, end
        duration = end - start
        used.add(key)
        durations.append(duration)
        if 2000 <= duration <= 20_000 and (han := _han(text)):
            segments.append((key, duration, han))
    observed = sum(spans[k][1] - spans[k][0] for k in used)
    total = sum(durations)
    return dict(visible=len(intervals), confirmed=confirmed, overlap=overlap, turns=len(durations),
                recordings=len(used), seconds=total / 1000, span_seconds=observed / 1000,
                density=total / observed if observed else None,
                duration=_quantiles(ms / 1000 for ms in durations),
                gaps=len(gaps), gap=_quantiles(ms / 1000 for ms in gaps),
                within_1s=sum(ms <= 1000 for ms in gaps), over_3s=sum(ms > 3000 for ms in gaps),
                **_rates(segments))


def visual(summary: dict) -> dict:
    """Use capture-clock daily counts only. No file-clock rows or inferred zero days."""
    daily = summary["daily"]
    dates = sorted(date.fromisoformat(k) for k in daily)
    values = sorted(daily.values(), reverse=True)
    if any(type(n) is not int or n <= 0 for n in values):
        raise ValueError("Expected positive daily media counts")
    n = sum(values)
    if summary.get("dated_n", n) != n or summary.get("dated_days", len(dates)) != len(dates):
        raise ValueError("Inconsistent dated media coverage")
    months = Counter()
    for day in dates:
        months[day.isoformat()[:7]] += daily[day.isoformat()]
    gaps = [(b - a).days for a, b in zip(dates, dates[1:])]
    longest = run = int(bool(dates))
    for gap in gaps:
        run = run + 1 if gap == 1 else 1
        longest = max(longest, run)
    span = (dates[-1] - dates[0]).days + 1 if dates else 0
    return dict(n=n, days=len(dates), span_days=span, coverage=len(dates) / span if span else None,
                peak=values[0] if n else None, top_1=values[0] / n if n else None,
                top_10=sum(values[:10]) / n if n else None,
                effective_days=n * n / sum(v * v for v in values) if n else None,
                day_counts=_quantiles(values), gaps=len(gaps), gap=_quantiles(gaps),
                consecutive=gaps.count(1), longest_run=longest, months=dict(months))
