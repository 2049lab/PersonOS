"""Map Kristal passage hits back to the exact parts of an authorized L2 reading."""

from __future__ import annotations

from datetime import datetime

from kristal.starter.passages import PassageMemory, PassageSource

RESULT_LIMIT = 10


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


def _source(row):
    end = max(datetime.fromisoformat(c["at"]) for c in row["citations"].values())
    return PassageSource(at=end, parts=tuple(part["text"] for part in parts(row)), order=row["id"])


class ReadingIndex:
    """One Kristal memory for standalone text or desktop text and vector retrieval."""

    def __init__(self, rows=None, revisions=None):
        self.memory = PassageMemory()
        self._scope = {}
        self._items = {}
        if rows is None:
            return
        try:
            if not isinstance(rows, dict):
                material = {}
                for row in rows:
                    key = row.get("item", row["id"])
                    if key in material:
                        raise ValueError("Ambiguous material")
                    material[key] = row
                rows = material
            self.sync(rows, revisions)
        except BaseException:
            self.close()
            raise

    def sync(self, rows, revisions, *, versions=None):
        if len({r["id"] for r in rows.values()}) != len(rows):
            raise ValueError("Ambiguous material")
        # The CLI receives only completed readings. Desktop scope also includes
        # originals without a reading, which have no prepared text passages.
        if revisions is None:
            revisions = {key: row["id"] for key, row in rows.items()}
        if versions is None:
            versions = {key: row.get("item_version", 1) for key, row in rows.items()}
            revisions = {key: revisions[key] for key in rows}
        self.memory.prepare(
            revisions, versions, lambda key: _source(rows[key]) if key in rows else None
        )
        self._scope = dict(revisions)
        self._items = rows.copy()

    def row(self, item_id):
        return self._items.get(item_id)

    def match(self, hit):
        row = self._items[hit.item]
        return dict(row, match=list(parts(row))[hit.part])

    def search(self, term, allowed=None):
        scope = self._scope if allowed is None else {
            i: self._scope[i] for i in allowed if i in self._scope
        }
        hits = self.memory.context(term, allowed=scope, limit=RESULT_LIMIT)
        return [
            self.match(hit) for hit in hits
            if hit.item in scope and hit.part is not None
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
