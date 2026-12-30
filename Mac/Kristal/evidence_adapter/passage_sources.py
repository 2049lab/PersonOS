"""Bind both TiMem views to the same authorized source."""

from __future__ import annotations

import hashlib
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Callable, Iterable, Iterator, Mapping

from timem.passages import Source

Documents = Callable[[list[str]], Iterable[dict[str, Any]]]
_EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)


def _alias(key: str) -> str:
    return "original:" + hashlib.sha256(key.encode()).hexdigest()


@dataclass(frozen=True)
class Views:
    """An immutable publication plan. A background writer retains its own snapshot."""

    revisions: dict[str, str]
    versions: dict[str, int]
    originals: dict[str, str]
    reviewed: set[str]
    aliases: dict[str, str]
    indexed: dict[str, str]
    indexed_versions: dict[str, int]

    @staticmethod
    def validate(revisions: Mapping[str, str], versions: Mapping[str, int]) -> None:
        if revisions.keys() != versions.keys():
            raise ValueError("A version is required for each passage source")
        for k, r in revisions.items():
            if not isinstance(k, str) or not k or not isinstance(r, str) or not r:
                raise ValueError("Expected nonempty source IDs and revisions")
            if type(versions[k]) is not int or versions[k] < 1:
                raise ValueError("Expected positive source versions")

    @staticmethod
    def layout(revisions: Mapping[str, str], originals: Mapping[str, str],
               reviewed: set[str]) -> tuple[dict[str, str], dict[str, str]]:
        if not originals.keys() <= revisions.keys() or not reviewed <= revisions.keys():
            raise ValueError("Unexpected original or reading")
        if not all(isinstance(r, str) and r for r in originals.values()):
            raise ValueError("Invalid original revision")
        aliases = {_alias(key): key for key in originals if key in reviewed}
        if not aliases.keys().isdisjoint(revisions):
            raise ValueError("Ambiguous original identity")
        indexed = dict(revisions)
        indexed.update((alias, originals[key]) for alias, key in aliases.items())
        return aliases, indexed

    @classmethod
    def of(cls, revisions: Mapping[str, str], versions: Mapping[str, int], originals: Mapping[str, str],
           reviewed: set[str]) -> Views:
        aliases, indexed = cls.layout(revisions, originals, reviewed)
        nums = dict(versions)
        nums.update((alias, versions[key]) for alias, key in aliases.items())
        return cls(dict(revisions), dict(versions), dict(originals), set(reviewed), aliases, indexed, nums)

    def visible(self, scope: Mapping[str, str], readings: bool) -> dict[str, str]:
        if scope is self.revisions and (readings or not self.reviewed):
            return self.indexed
        allowed = dict(scope) if readings else {k: v for k, v in scope.items() if k not in self.reviewed}
        allowed.update((alias, self.indexed[alias]) for alias, key in self.aliases.items() if key in scope)
        return allowed

    def export_trace(self, trace: dict, output: dict, visible: Mapping[str, str]) -> None:
        """Diagnostic traces use the same source IDs and visibility as the reader."""
        pool = {}
        for item, entry in trace.get("pool", {}).items():
            if item not in visible:
                continue
            key = self.aliases.get(item, item)
            if key in pool and "rank" in pool[key]:
                continue
            details = entry.copy()
            parent = details.pop("representative", None)
            if parent in visible:
                details["representative"] = self.aliases.get(parent, parent)
            pool[key] = details
        output.update(trace, pool=pool)

    def raw_text(self, previous: Views, previous_text: Mapping[str, str], load: Documents | None,
                 text: dict[str, str], changed: dict[str, Source]) -> None:
        """Read each changed original once. Missing or non-text originals have no text entry."""
        pending = {}
        for key, revision in self.originals.items():
            internal = _alias(key) if key in self.reviewed else key
            if (previous.originals.get(key) == revision and previous.indexed.get(internal) == self.indexed[internal]
                    and (key in self.reviewed) == (key in previous.reviewed)):
                if internal in previous_text:
                    text[internal] = self.indexed[internal]
            else:
                pending[key] = internal
        if not pending:
            return
        if load is None:
            raise ValueError("Missing original loader")
        for doc in load(list(pending)):
            key = doc["item"]
            internal = pending.pop(key, None)
            if not internal or self.versions[key] != doc["version"]:
                raise ValueError("Unexpected original version or duplicate original")
            if doc["chunks"]:
                changed[internal] = Source(
                    doc.get("at") or _EPOCH, tuple(doc["chunks"]), doc.get("order") or key, raw=True,
                    title=doc.get("title", ""), title_count=doc.get("title_count", 0),
                    turns=tuple(doc.get("turns", ())), independent=doc.get("independent", False),
                    channel=doc.get("channel", ""), context_types=frozenset(doc.get("context_types", ())),
                )
                text[internal] = self.indexed[internal]

    def documents(self, keys: list[str], load: Documents, originals: Documents | None) -> Iterator[dict[str, Any]]:
        """Preserve the original primary layout so existing vectors need no migration."""
        primary = {k for k in keys if k not in self.aliases}
        if primary:
            for row in load([k for k in keys if k in primary]):
                if row["item"] not in primary or row["version"] != self.versions[row["item"]]:
                    raise ValueError("Unexpected primary document")
                yield row
        extra = {self.aliases[k]: k for k in keys if k in self.aliases}
        if not extra:
            return
        if originals is None:
            raise ValueError("Missing original vector loader")
        for row in originals(list(extra)):
            key = row["item"]
            if key not in extra or row["version"] != self.versions[key]:
                raise ValueError("Unexpected original document")
            yield dict(item=extra[key], version=row["version"], chunks=row["chunks"])
