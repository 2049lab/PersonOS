"""Replay explicit, ordered readings. No text matching or inference by recency."""

from __future__ import annotations

LABELS = {
    "proposed": "提议，尚未采纳",
    "decided": "已定",
    "corrected": "更正后已定",
    "withdrawn": "已撤回",
    "insufficient": "证据不足",
    "conflict": "存在分歧，待核对",
    "superseded": "历史记录，已被后续说明取代",
}
DECISIONS = {"decided", "corrected"}


def replay(events):
    """Bind each change to a single earlier head, in the caller's verified scope.

    The caller resolves roles and source order. IDs are either local event numbers
    or segment IDs. A second proposal never silently cancels a decision.
    """
    result = {}
    for key, state, previous, role in events:
        if key in result or state not in (
            *DECISIONS,
            "proposed",
            "withdrawn",
            "insufficient",
        ):
            raise ValueError("Invalid decision event")
        if state in (*DECISIONS, "withdrawn") or previous is not None:
            if role != "user":
                raise ValueError("Missing owner evidence")
        if previous is None:
            if state in ("corrected", "withdrawn"):
                raise ValueError("Missing earlier decision")
        else:
            if type(previous) is not type(key) or previous not in result:
                raise ValueError("Unknown earlier decision")
            parent = result[previous]
            if parent["next"] is not None or state == "proposed":
                raise ValueError("Ambiguous decision change")
            if state == "decided" and parent["state"] in DECISIONS:
                raise ValueError("Expected an explicit correction")
            if state == "corrected" and parent["state"] not in DECISIONS:
                raise ValueError("Correction needs an earlier decision")
            if state == "withdrawn" and parent["state"] == "withdrawn":
                raise ValueError("Decision already withdrawn")
            parent.update(next=key, status="superseded", current=False)
        result[key] = dict(
            state=state,
            previous=previous,
            next=None,
            status=state,
            current=state in DECISIONS,
        )
    return result


def caption(event, quote):
    return f"{LABELS[event['status']]} · 「{quote}」"
