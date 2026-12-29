"""Compute descriptive activity statistics for a single source."""

from __future__ import annotations

from collections import Counter, defaultdict
from datetime import date


def _unit_stats(unit: str, counts: Counter[date]) -> dict:
    days = sorted(counts)
    run = longest = 1
    for previous, current in zip(days, days[1:]):
        run = run + 1 if (current - previous).days == 1 else 1
        longest = max(longest, run)
    return {
        "unit": unit,
        "count": sum(counts.values()),
        "days": len(days),
        "peak": max(counts.values()),
        "first": days[0].isoformat(),
        "last": days[-1].isoformat(),
        "streak": longest,
    }


def summarize(items: list[dict]) -> dict:
    """Sum duplicate unit-days and rank by count, then days, then unit name.

    The day leader ranks by days, then count, then unit name. Its share is
    coverage of distinct source days, which may overlap across units.
    """
    grouped = defaultdict(Counter)
    for item in items:
        unit, day, count = item["unit"], item["day"], item["count"]
        if not isinstance(unit, str) or not unit.strip():
            raise ValueError("unit must be a nonempty string")
        if type(count) is not int or count <= 0:
            raise ValueError("count must be a positive integer")
        parsed = date.fromisoformat(day) if isinstance(day, str) else None
        if parsed is None or parsed.isoformat() != day:
            raise ValueError("day must be a date in YYYY-MM-DD format")
        grouped[unit][parsed] += count

    units = [_unit_stats(unit, counts) for unit, counts in grouped.items()]
    units.sort(key=lambda row: (-row["count"], -row["days"], row["unit"]))
    total = sum(row["count"] for row in units)
    days = len({day for counts in grouped.values() for day in counts})

    def leader(key: str, denominator: int) -> dict | None:
        if not units:
            return None
        # max keeps the first row on ties, preserving the secondary ordering.
        top = max(units, key=lambda row: row[key])
        return {"unit": top["unit"], "value": top[key], "share": top[key] / denominator}

    return {
        "total": total,
        "days": days,
        "units": units,
        "top_count": leader("count", total),
        "top_days": leader("days", days),
    }
