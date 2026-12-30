"""Use Kristal 0.2.3 vector rows with a disposable, revision-aware SQLite page cache."""

from __future__ import annotations

import heapq
import math
from contextlib import closing, contextmanager
from functools import partial
from itertools import chain
from operator import itemgetter
from pathlib import Path
from typing import AbstractSet, Any, Iterable, Iterator

from kristal.domain.ports import VectorHit
from kristal.infrastructure.clients.sqlite import SQLite, to_sqlite
from kristal.infrastructure.storage.mysql.common import chunks, placeholders
from kristal.infrastructure.storage.mysql.standalone import SqlVectorIndex

from .vector_cache import Page, Scope, VectorCache, numpy_backend

_REFRESH_BATCH = 400


class CachedSQLite(SQLite):
    """Use the same connection lock as the inherited write transactions."""

    def __init__(self, *, path: Path):
        super().__init__(path=path)
        self._cache: VectorCache | None = None

    def close(self) -> None:
        with self._lock:
            self._cache = None
            super().close()

    @contextmanager
    def cached_read(self) -> Iterator[VectorCache]:
        with self._lock:
            conn = self.conn
            if conn.in_transaction:
                raise RuntimeError("Cannot query unpublished vectors")
            if self._cache is None:
                self._cache = VectorCache(self)
            conn.execute("BEGIN")
            try:
                yield self._cache
            finally:
                conn.execute("ROLLBACK")

    def iter_rows(self, sql: str, params: tuple = ()) -> Iterator[dict[str, Any]]:
        """Consume within a short read scope. Keep large encoded payloads off the heap."""
        with self._lock, closing(self.conn.execute(to_sqlite(sql), tuple(params))) as cursor:
            for row in cursor:
                yield dict(row)


def _norm(v: list[float]) -> list[float]:
    n = math.sqrt(sum(x * x for x in v))
    return [x / n for x in v] if n else v


def _scope(account_domain: str, user_id: str, memory_type: str, label_ids: list[str], levels: list[str]) -> Scope:
    return account_domain, user_id, memory_type, tuple(sorted(set(label_ids))), tuple(sorted(set(levels)))


class CachedVectorIndex(SqlVectorIndex):
    """Score each memory's best eligible chunk before applying the SQL result limit."""

    db: CachedSQLite

    def warm(self, account_domain: str, user_id: str, memory_type: str,
             label_ids: list[str], levels: list[str], *, rows: int, dim: int) -> bool:
        if not label_ids:
            return False
        scope = _scope(account_domain, user_id, memory_type, label_ids, levels)
        with self.db.cached_read() as cache:
            loaded = cache.warm(self.db, scope, partial(self._rows, scope), rows, dim)
        if loaded:
            numpy_backend()
        return loaded

    def nearest(self, account_domain: str, user_id: str, memory_type: str, vector: list[float],
                label_ids: list[str], levels: list[str], limit: int, *,
                best_per_memory: AbstractSet[str]) -> list[VectorHit]:
        if not label_ids or not best_per_memory:
            return []
        scope = _scope(account_domain, user_id, memory_type, label_ids, levels)
        q = _norm(list(vector))

        def rank(pages: Iterable[Page]) -> Iterator[tuple[str, int, float]]:
            for page in pages:
                yield from page.ranked(q, allowed=best_per_memory, limit=limit)

        tail = []
        with self.db.cached_read() as cache:
            pages, overflow = cache.read(self.db, scope, partial(self._rows, scope))
            if overflow is not None:
                tail = _top_chunks(rank(overflow), limit, best_per_memory)
        # Score immutable pages outside the transaction. On ties the prefix wins.
        suffix = ((h.memory_id, h.chunk, h.score) for h in tail)
        return _top_chunks(chain(rank(pages), suffix), limit, best_per_memory)

    def _rows(self, scope: Scope, dirty: set[str] | None = None,
              resume: int | None = None) -> Iterator[dict[str, Any]]:
        """Refresh dirty rows before the cache boundary, or stream from that boundary onward."""
        domain, user, memory_type, labels, levels = scope
        # SQLite otherwise favors the scope index and scans the user's entire vector set.
        source = self.t
        if dirty is not None:
            source += f" INDEXED BY {self.db.table('vectors__idx_memory')}"
        groups = list(chunks(sorted(dirty), _REFRESH_BATCH)) if dirty is not None else [()]
        streams = []
        for part in chunks(labels):
            where = f"account_domain=%s AND user_id=%s AND memory_type=%s AND label_id IN ({placeholders(len(part))})"
            params = [domain, user, memory_type, *part]
            if levels:
                where += f" AND level IN ({placeholders(len(levels))})"
                params += list(levels)
            if resume is not None:
                where += " AND rowid < %s" if dirty is not None else " AND rowid >= %s"
                params.append(resume)
            for ids in groups:
                extra = f" AND memory_id IN ({placeholders(len(ids))})" if ids else ""
                selection = f"{source} WHERE {where}{extra}"
                if ids:
                    # Order the affected rowids only, never sort a batch of encoded payloads.
                    selection = f"{self.t} WHERE rowid IN (SELECT rowid FROM {selection})"
                sql = f"SELECT rowid AS ordinal, memory_id, chunk, vector FROM {selection}"
                streams.append(self.db.iter_rows(sql + " ORDER BY rowid", (*params, *ids)))
        if streams:
            yield from streams[0] if len(streams) == 1 else heapq.merge(*streams, key=itemgetter("ordinal"))


def _top_chunks(rows: Iterable[tuple[str, int, float]], limit: int,
                best_per_memory: AbstractSet[str]) -> list[VectorHit]:
    # Preserve the position of the winning chunk, including across equal scores.
    best: dict[str, tuple[float, int, str, int]] = {}
    for pos, (mid, chunk, score) in enumerate(rows):
        if mid not in best_per_memory:
            continue
        previous = best.get(mid)
        if previous is None or score > -previous[0]:
            best[mid] = (-score, pos, mid, chunk)
    return [VectorHit(mid, -neg, chunk) for neg, _, mid, chunk in heapq.nsmallest(limit, best.values())]
