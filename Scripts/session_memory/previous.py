"""Rebind the reviewed AI slice from the combined L2 export to the current SDK snapshot."""

from __future__ import annotations

import json
import re
from pathlib import Path

import local_inputs
import story_sources as sources
import term_review
from reading import digest, passages


def load(path, model):
    path = Path(path)
    rows = {}
    if not path.is_file() or path.is_symlink() or path.stat().st_mode & 0o077:
        raise PermissionError("Private export required")
    with path.open() as lines:
        for line in lines:
            row = json.loads(line)
            if row.get("stream") != "AI" or row.get("model") != model:
                continue
            if row["id"] in rows:
                raise ValueError("Duplicate reading")
            rows[row["id"]] = row
    panel = path.with_suffix(".html")
    if panel.is_file():
        if panel.is_symlink() or panel.stat().st_mode & 0o077:
            raise PermissionError("Private reading page required")
        data = panel.read_text()
        start = '<script type="application/json" id="data">'
        if data.count(start) != 1:
            raise ValueError("Invalid reading page")
        # Parse the inert embedded data only. Reuse the reviewed, masked evidence.
        items = json.loads(data.split(start, 1)[1].split("</script>", 1)[0])["items"]
        keys = (
            "agent",
            "stream",
            "date",
            "title",
            "summary",
            "summary_refs",
            "claims",
            "signals",
            "version",
        )
        for item in items:
            prior = rows.get(item["id"])
            if prior is None:
                continue
            if (
                any(prior[k] != item[k] for k in keys)
                or prior["citations"].keys() != item["evidence"].keys()
            ):
                raise ValueError("Mismatched reading page")
            if not all(
                isinstance(v, str) and v.strip() for v in item["evidence"].values()
            ):
                raise ValueError("Missing evidence")
            prior["evidence"] = item["evidence"]
    return rows


def labels(db, path, model):
    if not path:
        return
    cache = json.loads(Path(path).read_bytes())
    pairs = [
        (k, v, model)
        for k, v in cache.items()
        if re.fullmatch("[0-9a-f]{64}", k) and v in term_review.LABELS
    ]
    with db:
        db.execute("delete from term_labels")
        db.executemany("insert into term_labels values(?,?,?)", pairs)
        db.execute("delete from features")


def rebind(item, rows):
    """The legacy revision covers every turn, including turns not selected as evidence."""
    thread = sources._discovery_thread("PersonOS", item["payload"], item["external_id"])
    prior = rows.get(thread[:16])
    if not prior or prior["agent"] != item["metadata"]["source"]:
        return None
    turns, seen, locators = [], set(), {}
    for n, m in enumerate(local_inputs.stats.visible_messages(item), 1):
        key = m.get("id")
        if m.get("role") not in ("user", "assistant") or not key:
            continue
        if key in seen:
            return None
        seen.add(key)
        owner = m["role"] == "user"
        body = (
            sources._owner_message(m, None, True)
            if owner
            else sources.plain(m.get("content", []))
        )
        if not body or not body.strip() or not m.get("at"):
            continue
        ptr = sources.digest(thread + "|" + key)
        turns.append((ptr, m["at"], body))
        ref = ("U" if owner else "A") + str(n)
        locators[ref] = (dict(ptr=ptr, at=m["at"]), m)
    if digest(turns) != prior["revision"]:
        return None
    refs = set(prior["summary_refs"])
    if not refs:
        return None
    for entry in prior["claims"] + prior["signals"]:
        if not entry["refs"]:
            return None
        refs.update(entry["refs"])
    if refs != prior["citations"].keys():
        return None
    citations, evidence = {}, {}
    for ref in sorted(refs):
        if ref not in locators:
            return None
        citation, m = locators[ref]
        if prior["citations"][ref] != citation:
            return None
        raw = sources.plain(m["content"])
        offset, excerpt = next(
            ((p, t[:420]) for p, t in passages(raw) if t.strip()), (0, "")
        )
        if "evidence" in prior:
            excerpt = prior["evidence"][ref]
            offset = raw.find(excerpt) if raw.count(excerpt) == 1 else None
        citations[ref] = dict(
            citation,
            id=m["id"],
            role=m["role"],
            offset=offset,
            length=len(excerpt) if offset is not None else None,
        )
        evidence[ref] = excerpt
    return dict(prior, citations=citations, evidence=evidence, reused=True)
