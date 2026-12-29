"""Descriptive calendar statistics for one series of observed positive day counts."""

from __future__ import annotations

from datetime import date
from math import fsum, log1p, sqrt
from statistics import median

_MIN_WEEKDAY = 3
_MIN_FENCE = 8
_MIN_PAIRS = 10
_LAGS = (1, 7, 14, 28)
_LIMIT = 12


def _quartiles(values: list[int]) -> tuple[float, float]:
    """Linear interpolation on zero-based ranks (n - 1) * p."""
    ordered = sorted(values)

    def at(numerator: int) -> float:
        i, remainder = divmod((len(ordered) - 1) * numerator, 4)
        if not remainder:
            return ordered[i]
        return ordered[i] + (ordered[i + 1] - ordered[i]) * remainder / 4

    return at(1), at(3)


def _weekday(values: list[int]) -> dict:
    enough = len(values) >= _MIN_WEEKDAY
    q1, q3 = _quartiles(values) if enough else (None, None)
    return dict(days=len(values), total=sum(values), median=median(values) if enough else None,
                q1=q1, q3=q3)


def _extremes(observed: dict[date, int]) -> dict:
    values = list(observed.values())
    center = median(values) if values else None
    mad = q1 = q3 = iqr = method = low = high = None
    if len(values) >= 3:
        mad = median(abs(n - center) for n in values)
        q1, q3 = _quartiles(values)
        iqr = q3 - q1
    if len(values) >= _MIN_FENCE:
        if mad:
            radius = 3.5 * 1.4826 * mad
            method, low, high = "mad", center - radius, center + radius
        elif iqr:
            method, low, high = "iqr", q1 - 1.5 * iqr, q3 + 1.5 * iqr
    outliers = []
    if method:
        outliers = [(day, n) for day, n in observed.items() if n < low or n > high]
        outliers.sort(key=lambda pair: (-abs(pair[1] - center), pair[0]))
    return dict(median=center, mad=mad, q1=q1, q3=q3, iqr=iqr, method=method,
                low=low, high=high, extreme_count=len(outliers) if method else None,
                extremes=[dict(day=d.isoformat(), n=n) for d, n in outliers[:_LIMIT]])


def _lag(logs: dict[int, float], distance: int) -> dict:
    """Only pair exact calendar offsets, with an observed value on each side."""
    pairs = [(v, logs[d + distance]) for d, v in logs.items() if d + distance in logs]
    result = dict(lag=distance, pairs=len(pairs), r=None)
    if len(pairs) < _MIN_PAIRS:
        return result
    left, right = zip(*pairs)
    if min(left) == max(left) or min(right) == max(right):
        return result
    mx, my = fsum(left) / len(pairs), fsum(right) / len(pairs)
    xx = fsum((x - mx) ** 2 for x in left)
    yy = fsum((y - my) ** 2 for y in right)
    xy = fsum((x - mx) * (y - my) for x, y in pairs)
    result["r"] = max(-1.0, min(1.0, xy / sqrt(xx * yy)))
    return result


def mine(days: dict[str, int]) -> dict:
    """Return Monday-first weekday groups, robust fences and paired log1p correlations.

    All denominators refer to observed days or pairs. Calendar holes are unknown.
    A null extreme count means no usable fence. A zero means none crossed it.
    """
    observed, weekdays = {}, [[] for _ in range(7)]
    for key, n in days.items():
        if not isinstance(key, str) or type(n) is not int or n <= 0:
            raise ValueError("Expected a calendar date and a positive integer")
        when = date.fromisoformat(key)
        if when.isoformat() != key:
            raise ValueError("Expected YYYY-MM-DD")
        observed[when] = n
        weekdays[when.weekday()].append(n)
    logs = {d.toordinal(): log1p(n) for d, n in observed.items()}
    return dict(n=len(observed), total=sum(observed.values()), **_extremes(observed),
                weekdays=[_weekday(group) for group in weekdays],
                lags=[_lag(logs, lag) for lag in _LAGS])
