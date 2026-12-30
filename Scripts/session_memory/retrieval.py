"""Map Kristal passage hits back to the exact parts of an authorized L2 reading."""

from __future__ import annotations

import sqlite3
from contextlib import closing
from datetime import datetime

from evidence_adapter import PassageMemory, PassageSource
from timem.evidence import EvidencePolicy

RESULT_LIMIT = 10
CITATION_LIMIT = 8
WINDOW = 480
OVERLAP = 48


class Changed(RuntimeError):
    """The desktop and CLI snapshots must describe the same authorized readings."""


def _material(rows):
    if isinstance(rows, dict):
        return rows
    result = {}
    for row in rows:
        key = row.get("item", row["id"])
        if key in result:
            raise ValueError("Ambiguous material")
        result[key] = row
    return result


def parts(row):
    yield dict(
        kind="摘要",
        text=row["title"] + "\n" + row["summary"],
        refs=row["summary_refs"],
        path="$.summary",
    )
    for i, c in enumerate(row["claims"]):
        yield dict(
            kind=c.get("basis", "材料陈述"),
            text=c["about"] + " · " + c["text"],
            refs=c["refs"],
            path=f"$.claims[{i}]",
        )
    for i, s in enumerate(row["signals"]):
        yield dict(
            kind="回读问题",
            text=s["question"] + "\n" + s["why"],
            refs=s["refs"],
            path=f"$.signals[{i}]",
        )
    for name, text in row["evidence"].items():
        if text.strip():
            yield dict(kind="引文", path=f"$.evidence.{name}", text=text, refs=[name])


def spans(text):
    start = 0
    while start < len(text):
        end = start + WINDOW
        section = text[start:end]
        if part := section.strip():
            yield start + len(section) - len(section.lstrip()), part
        if end >= len(text):
            return
        start = end - OVERLAP


def windows(text):
    for _, part in spans(text):
        yield part


def _source(row):
    end = max(datetime.fromisoformat(c["at"]) for c in row["citations"].values())
    material = list(parts(row))
    return PassageSource(at=end, parts=tuple(p["text"] for p in material), order=row["id"],
                         vector_lengths=tuple(len(w) for p in material for w in windows(p["text"])),
                         quotes=frozenset(i for i, p in enumerate(material) if p["kind"] == "引文"))


class ReadingIndex:
    """One Kristal memory for standalone text or desktop text and vector retrieval."""

    def __init__(self, rows=None, revisions=None):
        self.memory = PassageMemory()
        self._scope = {}
        self._items = {}
        if rows is None:
            return
        try:
            self.sync(_material(rows), revisions)
        except BaseException:
            self.close()
            raise

    def sync(self, rows, revisions, *, versions=None, originals=None, load_originals=None):
        if len({r["id"] for r in rows.values()}) != len(rows):
            raise ValueError("Ambiguous material")
        # The CLI receives only completed readings. Desktop scope also includes
        # the authorized originals, including turns omitted from the readings.
        if revisions is None:
            revisions = {key: row["id"] for key, row in rows.items()}
        if versions is None:
            versions = {key: row.get("item_version", 1) for key, row in rows.items()}
            revisions = {key: revisions[key] for key in rows}
        self.memory.prepare(
            revisions, versions, lambda key: _source(rows[key]) if key in rows else None,
            originals=originals, load_originals=load_originals,
        )
        self._scope = dict(revisions)
        self._items = rows.copy()

    def row(self, item_id):
        return self._items.get(item_id)

    def match(self, hit):
        row = self._items[hit.item]
        if hit.part is None:
            from search_index import passages

            return dict(row, match=passages(row)[hit.vector["chunk"]])
        passages = list(parts(row))
        primary = passages[hit.part]
        # Keep the primary text and its references first. Additional passages
        # from the same session can contribute different supporting turns.
        refs = dict.fromkeys(ref for i in (hit.part, *hit.parts) for ref in passages[i]["refs"])
        return dict(row, match=dict(primary, refs=list(refs)[:CITATION_LIMIT]))

    def search(self, term, allowed=None):
        scope = self._scope if allowed is None else {
            i: self._scope[i] for i in allowed if i in self._scope
        }
        hits = self.memory.context(term, allowed=scope, limit=RESULT_LIMIT, policy=EvidencePolicy())
        return [
            self.match(hit) for hit in hits
            if hit.item in scope and not hit.raw and hit.segment
            and hit.version == self._items[hit.item].get("item_version", 1)
        ]

    def close(self):
        self.memory.close()
        self._scope.clear()
        self._items.clear()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def search(rows, term):
    with ReadingIndex(rows) as index:
        return index.search(term)


def search_installed(rows, term, *, support, archive):
    """Attach the existing desktop collection only for this CLI's authorized L2 scope."""
    import search_sources
    from search_index import SharedIndex

    material = _material(rows)
    if not material:
        return []
    try:
        view = search_sources.snapshot(support, archive)
        # Fingerprint the ordered payload. Evidence order determines window numbers.
        if material.keys() != view.readings.keys() or any(
            search_sources.digest(row) != search_sources.digest(view.readings[key])
            for key, row in material.items()
        ):
            raise Changed()
        index = ReadingIndex(material, view.items)
        with closing(SharedIndex(support, catalog=index)) as shared:
            try:
                shared.acquire(existing_only=True)
            except (OSError, RuntimeError, ValueError, sqlite3.Error):
                # The optional store may be unavailable or use a different encoder.
                # Keep only this CLI's prepared text and never repair a shared store.
                pass
            result = index.search(term)
        if view.stamp != search_sources.stamp(support, archive):
            raise Changed()
        return result
    except search_sources.RevisionChanged as exc:
        raise Changed() from exc
