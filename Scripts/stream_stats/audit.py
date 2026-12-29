"""Check additive populations in an aggregate report. Never serialize input values."""
from __future__ import annotations

import math
import unicodedata
from collections import Counter
from datetime import date, timedelta

_TIME, _IM, _TURN, _AI, _VOICE, _MEDIA = "时间与记录", "聊天汇总", "消息间隔", "AI 输入", "转写与字速", "照片与视频"
_IM_TAGS = ("本人发出", "收发交替", "本人连发", "有收有发", "收后发", "发后收")
_AI_TAGS = ("带问号", "重试字样", "多次输入", "后续带问号")
_PAIRS = ("valid", "blocked", "tied", "unplaced")
_DECISIONS = frozenset(("保留", "忽略"))


def _tags(data):
    return {r["label"]: r for r in data.get("tags", []) if r.keys() >= {"label", "hits", "total"}}


def _term_checks(data, verify, explicit):
    """At most three checks per population. Older reports omit some evidence."""
    words = (data.get("words") or {}).values()
    label = "词项与筛选"

    def ordered(*values):
        counts = [v for v in values if v is not None]
        return all(type(v) is int and v >= 0 for v in counts) and counts == sorted(counts)

    def sums(counts, total):
        return (counts is None or (all(type(v) is int and v >= 0 for v in counts.values())
                                   and (total is None or sum(counts.values()) == total)))

    signals, lexical = [], []
    for word in words:
        unique, n = word.get("unique"), word.get("n")
        if signal := word.get("signal"):
            pct = signal.get("pct")
            signals.append(ordered(signal.get("linked"), signal.get("support"), unique, n)
                           and sums(signal.get("forms"), n)
                           and (pct is None or (type(pct) in (float, int) and 0 <= pct <= 1)))
        if nlp := word.get("nlp"):
            lexical.append(ordered(nlp.get("matches"), nlp.get("samples"), unique, n)
                           and sums(nlp.get("tags"), nlp.get("matches")))
    if signals:
        verify(label, all(signals))
    if lexical:
        verify(label, all(lexical))
    review = data.get("review")
    checked = [w for w in words if "review" in w]
    if review is None and not checked:
        return

    def eligible(word):
        return word.get("kind") in ("自动词串", "英文整词") and word.get("word") not in explicit

    # Missing decisions are allowed for partial coverage, never as a third label.
    actual = Counter(w["review"]["label"] for w in checked)
    verify(label, isinstance(review, dict) and actual.keys() <= _DECISIONS
           and all(eligible(w) for w in checked)
           and type(review["selected"]) is int and review["selected"] == sum(map(eligible, words))
           and type(review["checked"]) is int and review["checked"] == len(checked)
           and review["counts"].keys() <= _DECISIONS
           and sums(review["counts"], len(checked))
           and all(review["counts"].get(k, 0) == actual[k] for k in _DECISIONS))


def _term_tree(sample, verify, explicit):
    _term_checks(sample, verify, explicit)
    for child in sample.get("filters", {}).values():
        _term_tree(child, verify, explicit)


def _time(data, verify):
    if "rows" not in data:
        return
    n = data["rows"]
    if "groups" in data:
        verify(_TIME, sum(g["n"] for g in data["groups"]) == n)
        if "chars" in data and all("chars" in g for g in data["groups"]):
            verify(_TIME, sum(g["chars"] for g in data["groups"]) == data["chars"])
    if "heat" in data:
        verify(_TIME, sum(map(sum, data["heat"])) == n)
    echo = data.get("echo", {})
    if echo.keys() >= {"n", "unique", "repeats"} and "distinct_rows" in data:
        verify("文本去重", echo["n"] == n == echo["unique"] + echo["repeats"])
        verify("文本去重", data["distinct_rows"] == echo["unique"])
        if "bins" in echo:
            for field in ("n", "unique", "repeats"):
                verify("文本去重", echo[field] == sum(b[field] for b in echo["bins"]))
    if "days" not in data:
        return
    verify(_TIME, sum(data["days"].values()) == n)
    weekdays, weeks, active = Counter(), Counter(), Counter()
    for day, count in data["days"].items():
        stamp = date.fromisoformat(day)
        start = (stamp - timedelta(days=stamp.weekday())).isoformat()
        weekdays[stamp.weekday()] += count
        weeks[start] += count
        active[start] += 1
    if "heat" in data:
        verify(_TIME, [sum(row) for row in data["heat"]] == [weekdays[i] for i in range(7)])
    rhythm = data.get("rhythm", {})
    if rhythm.keys() >= {"n", "total", "weekdays"}:
        verify(_TIME, rhythm["n"] == len(data["days"]) and rhythm["total"] == n)
        verify(_TIME, [w["total"] for w in rhythm["weekdays"]] == [weekdays[i] for i in range(7)])
        verify(_TIME, sum(w["days"] for w in rhythm["weekdays"]) == rhythm["n"])
    if "weeks" in data:
        verify(_TIME, [(w["start"], w["n"], w["days"]) for w in data["weeks"]] ==
               [(k, weeks[k], active[k]) for k in sorted(weeks)])


def _turns(data, verify):
    tags = _tags(data)
    if "本人发出" in tags and "rows" in data:
        verify(_IM, tags["本人发出"]["hits"] == data["rows"])
    t = data.get("turns") or {}
    if not t.keys() >= {"candidates", *_PAIRS}:
        return
    verify(_TURN, sum(t[k] for k in _PAIRS) == t["candidates"] and all(t[k] >= 0 for k in _PAIRS))
    if tags.keys() >= {"本人发出", "有收有发"}:
        verify(_TURN, t["candidates"] == tags["本人发出"]["total"] - tags["有收有发"]["total"])
    if "gaps" not in t:
        return
    gaps = t["gaps"]
    verify(_TURN, len(gaps) == 5 and gaps[0]["n"] == t["valid"])
    verify(_TURN, all(len(g["bins"]) == 6 and sum(g["bins"]) == g["n"] for g in gaps))
    verify(_TURN, gaps[0]["bins"] == [sum(column) for column in zip(*(g["bins"] for g in gaps[1:]))])
    n, incoming, outgoing, sent, received = (g["n"] for g in gaps)
    for label, hits, total in (("收发交替", incoming+outgoing, n), ("本人连发", sent, n),
                               ("收后发", incoming, incoming+received), ("发后收", outgoing, outgoing+sent)):
        if label in tags:
            verify(_TURN, (tags[label]["hits"], tags[label]["total"]) == (hits, total))


def _union(whole, parts, group, verify):
    if not whole or not parts:
        return

    def additive(total, rows, fields):
        for field in fields:
            if field in total and all(field in row for row in rows):
                verify(group, total[field] == sum(row[field] for row in rows))

    additive(whole, parts, ("rows", "chars"))
    if "groups" in whole and all("groups" in p for p in parts):
        verify(group, len(whole["groups"]) == sum(len(p["groups"]) for p in parts))
    if "days" in whole and all("days" in p for p in parts):
        days = Counter()
        for part in parts:
            days.update(part["days"])
        verify(group, days == whole["days"])
    if "heat" in whole and all("heat" in p for p in parts):
        verify(group, whole["heat"] == [[sum(c) for c in zip(*row)]
                                        for row in zip(*(p["heat"] for p in parts))])
    tags, sub = _tags(whole), [_tags(p) for p in parts]
    for name in (_IM_TAGS if group == _IM else _AI_TAGS):
        if name in tags and all(name in t for t in sub):
            additive(tags[name], [t[name] for t in sub], ("hits", "total"))
    if "turns" in whole and all("turns" in p for p in parts):
        t, subsets = whole["turns"], [p["turns"] for p in parts]
        additive(t, subsets, ("candidates", *_PAIRS))
        if "gaps" in t and all("gaps" in s for s in subsets):
            for gap, *others in zip(t["gaps"], *(s["gaps"] for s in subsets)):
                verify(group, gap["bins"] == [sum(c) for c in zip(*(g["bins"] for g in others))])


def _speech(data, verify):
    voice, rate = data.get("voice", {}), data.get("rate", {})
    accepted = rate.get("accepted", {})
    if rate.keys() >= {"input_segments", "excluded"} and "segments" in accepted:
        verify(_VOICE, rate["input_segments"] == sum(rate["excluded"].values()) + accepted["segments"])
    for key, other, field in (("visible", rate, "input_segments"), ("confirmed", rate, "owner_segments"),
                              ("overlap", rate.get("excluded", {}), "overlap"), ("rate_turns", accepted, "segments"),
                              ("rate_recordings", accepted, "recordings"), ("han", accepted, "han_chars"),
                              ("rate_seconds", accepted, "seconds"), ("rate", accepted, "chars_per_minute")):
        if key in voice and field in other:
            a, b = voice[key], other[field]
            verify(_VOICE, a == b or (a is not None and b is not None and math.isclose(a, b)))
    if voice.keys() >= {"turns", "overlap", "confirmed"}:
        verify(_VOICE, voice["turns"] + voice["overlap"] == voice["confirmed"])
    if voice.keys() >= {"rate_turns", "rate_seconds", "rate_recordings", "by_recording"}:
        records = voice["by_recording"]
        verify(_VOICE, len(records) == voice["rate_recordings"])
        verify(_VOICE, sum(r["turns"] for r in records) == voice["rate_turns"])
        verify(_VOICE, math.isclose(math.fsum(r["seconds"] for r in records), voice["rate_seconds"]))


def _media(data, verify):
    for parts, total in (("daily", "dated_n"), ("dated_hours", "dated_n"), ("clocks", "n")):
        if parts in data and total in data:
            counts = data[parts]
            verify(_MEDIA, sum(counts.values() if isinstance(counts, dict) else counts) == data[total])
    visual = data.get("visual", {})
    for key, field in (("dated_n", "n"), ("dated_days", "days")):
        if key in data and field in visual:
            verify(_MEDIA, data[key] == visual[field])
    if "daily" in data and "months" in visual:
        months = Counter()
        for day, n in data["daily"].items():
            months[day[:7]] += n
        verify(_MEDIA, months == visual["months"])
    if "frames" in data and "n" in data:
        frame = Counter(data["frames"])
        counts = [frame[f"faces_{i}"] for i in range(5)]
        verify(_MEDIA, frame["n"] == data["n"] == frame["failed"] + sum(counts))
        verify(_MEDIA, frame["detected"] == sum(counts[1:]) and frame["gps"] <= data["n"])


def _inspect(result, verify):
    samples = result.get("samples", {})
    explicit = {unicodedata.normalize("NFKC", t).casefold().strip() for t in result.get("terms", [])}
    for sample in [*samples.values(), result.get("im_all", {}), result.get("ai_all", {})]:
        _term_tree(sample, verify, explicit)
    apps = [samples[k] for k in ("Hi", "微信") if k in samples]
    combined = result.get("im_all", {})
    for sample in apps + [combined]:
        filters = sample.get("filters", {})
        for data in [sample, *filters.values()]:
            _time(data, verify)
            _turns(data, verify)
        _union(sample, list(filters.values()), _IM, verify)
    _union(combined, apps, _IM, verify)
    for name, whole in combined.get("filters", {}).items():
        if all("filters" in app for app in apps):
            _union(whole, [app["filters"][name] for app in apps if name in app["filters"]], _IM, verify)
    ai = [d for d in samples.values() if d.get("kind") in ("agent", "prompt")]
    merged = result.get("ai_all", {})
    _union(merged, ai, _AI, verify)
    for data in ai + [merged]:
        _time(data, verify)
        tags = _tags(data)
        if "groups" in data and "rows" in data:
            n, rooms = data["rows"], len(data["groups"])
            code = data.get("code", {})
            if code.keys() >= {"n", "rooms"}:
                verify(_AI, (code["n"], code["rooms"]) == (n, rooms))
                if "带问号" in tags and "after" in code.get("questions", {}):
                    verify(_AI, code["questions"]["after"] == tags["带问号"]["hits"])
            for name in _AI_TAGS:
                if name in tags:
                    denominator = {"多次输入": rooms, "后续带问号": n-rooms}.get(name, n)
                    verify(_AI, tags[name]["total"] == denominator and 0 <= tags[name]["hits"] <= denominator)
    for data in samples.values():
        if data.get("kind") in ("speech", "document"):
            _time(data, verify)
    _speech(samples.get("Sayver", {}), verify)
    for data in result.get("media", {}).values():
        _media(data, verify)
    for data in result.get("activity", {}).values():
        if isinstance(data, dict) and data.keys() >= {"units", "total"}:
            verify("逐日活动", data["total"] == sum(row["count"] for row in data["units"]))


def check(result: dict) -> dict:
    counts = Counter()

    def verify(group, condition):
        if not condition:
            raise ValueError("Inconsistent totals")
        counts[group] += 1

    try:
        _inspect(result, verify)
    except (ArithmeticError, AttributeError, IndexError, KeyError, TypeError, ValueError):
        raise ValueError("汇总统计未通过一致性核验。") from None
    return dict(checks=sum(counts.values()), groups=[dict(label=k, checks=v) for k, v in counts.items()])
