"""Bind semantic readings to exact, role-checked dialogue excerpts before publication."""

from __future__ import annotations

from collections import defaultdict

from memory_conclusions import LABELS, caption, replay
from memory_decision_history import binding, resolve

PERSONAL = ("action", "decision", "intent")


def exact(text, citation):
    span = citation.get("span")
    if (
        not isinstance(span, list)
        or len(span) != 2
        or any(type(n) is not int for n in span)
    ):
        return False
    start, end = span
    return (
        0 <= start < end <= len(text)
        and text[start:end] == citation.get("quote")
        and bool(text[start:end].strip())
    )


def supported(answer):
    """TiMem attribution numbers user quotes only, not the whole evidence array."""
    users = [i for i, e in enumerate(answer["evidence"]) if e["role"] == "user"]
    refs = answer.get("support")
    if (
        not isinstance(refs, list)
        or not refs
        or any(type(n) is not int or not 0 <= n < len(users) for n in refs)
    ):
        raise ValueError("Invalid personal support")
    return [users[n] for n in refs]


def owner_note(meta):
    return (
        meta.get("library") == "PersonOS"
        and meta.get("channel") == "manual"
        and meta.get("kind") == "journal"
    )


def check_note(text, meta, answer):
    if (
        not owner_note(meta)
        or not exact(text, answer)
        or answer.get("evidence")
        != [dict(role="user", quote=answer["quote"], span=answer["span"])]
    ):
        raise ValueError("Unverified authored note")


def check_dialogue(text, entries, answer):
    cursor = 0
    intervals = []
    for entry in entries:
        body = entry["content"][0]["text"]
        start = text.index(" | ", cursor) + 3
        cursor = start + len(body)
        if text[start:cursor] != body:
            raise ValueError("Altered dialogue")
        intervals.append((start, cursor, entry["role"]))
    evidence = answer.get("evidence", [])
    if {e["role"] for e in entries} != {e["role"] for e in evidence}:
        raise ValueError("One-sided review")
    seen = set()
    for e in evidence:
        if not exact(text, e):
            raise ValueError("Bad role quote")
        a, b = e["span"]
        if a in seen or not any(
            lo <= a < b <= hi and role == e["role"] for lo, hi, role in intervals
        ):
            raise ValueError("Ambiguous role evidence")
        seen.add(a)
    if not exact(text, answer) or not any(
        e["span"] == answer["span"] for e in evidence
    ):
        raise ValueError("Unbound main quote")
    if answer["kind"] in PERSONAL and not any(
        evidence[i]["span"] == answer["span"] for i in supported(answer)
    ):
        raise ValueError("Unsupported main quote")


def witnesses(ordered):
    """Ephemeral model numbers map to stable occurrences, even for repeated text."""
    for sid, a in ordered:
        for i, e in sorted(
            enumerate(a.get("evidence", ())), key=lambda pair: pair[1]["span"][0]
        ):
            yield f"{sid}#{e['span'][0]}", sid, i, e


def project(ordered, changes, bindings=None):
    """Resolve one observation. Only the independent attribution can authorize a fact."""
    bindings = bindings or {}
    readings = dict(ordered)
    refs = {key: (sid, i, e) for key, sid, i, e in witnesses(ordered)}
    if not changes.keys() <= refs.keys():
        raise ValueError("Unknown decision evidence")

    def local():
        for key, (_, _, e) in refs.items():
            if key not in changes:
                continue
            state, previous = changes[key]
            if key in bindings:
                binding(state, bindings[key], e)
                if state in ("corrected", "withdrawn") and previous is None:
                    state = (
                        "insufficient"  # Await the named source in another observation.
                    )
            yield key, state, previous, e["role"]

    events = replay(local())
    grouped = defaultdict(list)
    for key, event in events.items():
        sid, i, e = refs[key]
        answer = readings[sid]
        if key in bindings:
            event.update(
                binding=bindings[key],
                state=changes[key][0],
                local_previous=event["previous"],
            )
        if (
            event["current"] or (key in bindings and event["state"] == "corrected")
        ) and (answer["kind"] != "decision" or i not in supported(answer)):
            raise ValueError("Unattributed decision")
        grouped[sid].append(dict(event, id=key, ref=i))
    output = {}
    for sid, a in ordered:
        items = grouped[sid]
        if not items:
            if a["kind"] == "decision" or a.get("rejected_claim"):
                raise ValueError("Unreviewed decision")
            continue
        output[sid] = render(a, items, a["kind"])
    return output


def render(a, items, attribution):
    active = [x for x in items if x["current"]]
    heads = [x for x in items if x["next"] is None and x["status"] != "superseded"]
    focus = (active or heads or items)[-1]
    e = a["evidence"][focus["ref"]]
    status = focus["status"]
    kind = (
        "decision"
        if active
        else "unknown"
        if status in ("insufficient", "conflict")
        else "discussion"
    )
    texts = [caption(x, a["evidence"][x["ref"]]["quote"]) for x in heads]
    summary = {
        "decided": "用户明确采纳了这一选择。",
        "proposed": "对话中提出了方案，尚无采纳证据。",
        "corrected": "用户更改了先前的决定，以这次表述为准。",
        "withdrawn": "用户已撤回先前的选择。",
        "insufficient": "现有原句无法确认用户已作决定。",
        "conflict": "同一选择存在多种说法，尚无充分证据消除分歧。",
        "superseded": "这段记录仅供回顾，后续已有更新。",
    }[status]
    return dict(
        a,
        kind=kind,
        quote=e["quote"],
        span=e["span"],
        title=LABELS[status],
        summary=summary,
        memory="；".join(texts) if texts else LABELS["superseded"],
        open="",
        resolution=dict(attribution=attribution, events=items),
    )


def local_projection(ordered):
    """Replay persisted edges, never trust a stored 'current' flag or old prose."""
    originals = []
    changes = {}
    bindings = {}
    for sid, answer in ordered:
        resolution = answer.get("resolution")
        if resolution is None:
            originals.append((sid, answer))
            continue
        if not resolution["events"]:
            raise ValueError("Empty decision history")
        originals.append((sid, dict(answer, kind=resolution["attribution"])))
        for event in resolution["events"]:
            if (
                event["id"] in changes
                or type(event["current"]) is not bool
                or type(event["ref"]) is not int
            ):
                raise ValueError("Bad decision event")
            if "binding" in event:
                bindings[event["id"]] = event["binding"]
            changes[event["id"]] = (
                event["state"],
                event.get("local_previous", event["previous"]),
            )
    return project(originals, changes, bindings)


def verify_session(ordered):
    expected = local_projection(ordered)
    for sid, answer in ordered:
        if answer.get("resolution") is not None and answer != expected.get(sid):
            raise ValueError("Stale decision projection")


def reconcile(rows, answers, retired, *, verify=False, withheld=()):
    """Recompute from the original local readings, never previously projected heads."""
    sessions = defaultdict(list)
    for row in rows:
        if row.subtype == "agent.session" or "resolution" in answers[row.segment_id]:
            sessions[row.observation_id].append(row)
    fresh = dict(answers)
    for group in sessions.values():
        ordered = [
            (s.segment_id, answers[s.segment_id])
            for s in sorted(group, key=lambda s: s.seq)
        ]
        fresh.update(local_projection(ordered))
    resolve(rows, fresh, retired)
    for sid, a in fresh.items():
        r = a.get("resolution")
        if r is None:
            continue
        if verify:
            withheld = {
                e["anchor"]
                for e in answers[sid]["resolution"]["events"]
                if e.get("limited")
            }
        for event in r["events"]:
            if event["current"] and event["anchor"] in withheld:
                event.update(current=False, status="conflict", limited=True)
        value = render(a, r["events"], r["attribution"])
        if verify and value != answers[sid]:
            raise ValueError("Stale decision projection")
        answers[sid] = value


def overview(ids, answers, model):
    """Produce scoped rollups without re-summarizing withdrawn claims as facts."""
    material = [answers[sid] for sid in ids]
    affected = [a for a in material if a.get("resolution")]
    if not affected:
        return None
    heads = [
        a for a in affected if any(x["next"] is None for x in a["resolution"]["events"])
    ]
    active = [a for a in heads if a["kind"] == "decision"]
    other = [a for a in material if not a.get("resolution")]

    def recent(lines, limit):
        # Never truncate a negation or detach it from its quoted evidence.
        chosen = []
        remaining = limit
        for text in reversed(lines):
            if len(text) > remaining:
                chosen.append("较早或较长的记录请展开依据核对。")
                break
            chosen.append(text)
            remaining -= len(text) + 1
        return "\n".join(reversed(chosen))

    return dict(
        title=(active or heads or affected)[-1]["title"],
        summary=f"共 {len(affected)} 段涉及决定及变更。"
        + recent([a["summary"] for a in other], 1100),
        memory=recent([a["memory"] for a in heads], 1200)
        if heads
        else LABELS["superseded"],
        open=recent([a["open"] for a in other if a["open"]], 500),
        evidence=list(ids),
        model=model,
        policy="decision-history-1",
    )
