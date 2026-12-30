"""Local SQL backend for a TiMem vector collection."""

from __future__ import annotations

import hashlib
import json
import math
import os
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from tempfile import NamedTemporaryFile
from threading import Lock
from typing import Any, Iterable, Iterator

from kristal.domain.ports import Embedder, VectorDoc
from kristal.infrastructure.storage.mysql.common import chunks, placeholders
from kristal.infrastructure.storage.mysql.standalone import SqlLease
from kristal.infrastructure.storage.schema import sqlite_statements

from .vector_store import CachedSQLite, CachedVectorIndex

_DOMAIN, _USER, _TYPE, _LEVEL = "default", "local", "original_vectors", "original"
_SCOPE = (_DOMAIN, _USER, _TYPE, _LEVEL)
_WHERE = "account_domain=%s AND user_id=%s AND memory_type=%s AND level=%s"
_TASK = "Given a search query, retrieve relevant personal notes and conversation passages that answer it."
_EMBED_BATCH = 64  # [initial]
_WRITE_CHUNKS = 512  # [initial] keep each document intact
Row = dict[str, Any]


def _digest(value: Any) -> str:
    return hashlib.sha256(json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


@dataclass(frozen=True)
class _Document:
    item: str
    version: int
    texts: tuple[str, ...]
    digest: str

    @classmethod
    def parse(cls, row: Row) -> _Document:
        item, version, texts = row.get("item"), row.get("version"), row.get("chunks")
        if not isinstance(item, str) or not item.strip() or type(version) is not int or version < 1:
            raise ValueError("Invalid passage identity")
        if not isinstance(texts, (list, tuple)) or not texts or not all(isinstance(t, str) and t.strip() for t in texts):
            raise ValueError("Expected nonempty passage chunks")
        return cls(item, version, tuple(texts), _digest([item, version, texts]))


def _batches(documents: Iterable[_Document]) -> Iterator[list[_Document]]:
    batch: list[_Document] = []
    count = 0
    for doc in documents:
        if batch and count + len(doc.texts) > _WRITE_CHUNKS:
            yield batch
            batch, count = [], 0
        batch.append(doc)
        count += len(doc.texts)
    if batch:
        yield batch


def _check_directory(directory: Path) -> None:
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = directory.stat()
    if directory.is_symlink() or (os.name == "posix" and (info.st_uid != os.getuid() or info.st_mode & 0o077)):
        raise PermissionError("Expected a private passage directory")
    for name in ("manifest.json", "kristal.db", "kristal.db-wal", "kristal.db-shm", "kristal.db-journal"):
        path = directory / name
        if path.is_symlink() or (path.exists() and (not path.is_file() or path.stat().st_nlink != 1)):
            raise PermissionError("Expected a private regular file")


class EmbeddingUnavailable(RuntimeError):
    """Only provider failures may degrade a foreground publication to text."""


class PassageVectors:
    """A leased, one-owner vector store. The caller owns source authorization and the encoder."""

    def __init__(self, directory: Path, embedder: Embedder, *, model_id: str, existing_only: bool = False):
        if not model_id or type(embedder.dim) is not int or embedder.dim < 1:
            raise ValueError("Invalid embedding space")
        self.existing_only = existing_only
        self._withdraw_only = not getattr(embedder, "installed", True)
        if self._withdraw_only and existing_only:
            raise ValueError("No verified encoder for vector reads")
        if (existing_only or self._withdraw_only) and not (directory / "kristal.db").is_file():
            raise ValueError("Missing existing vector index")
        _check_directory(directory)
        self._path = directory / "manifest.json"
        self._embedder = embedder
        self._space = _digest([_TYPE, 2, model_id, embedder.dim])
        self._writer, self._reader, self._state = Lock(), Lock(), Lock()
        self._lookup: tuple[dict[str, str], list[str]] | None = None
        self._closed = False
        database = directory / "kristal.db"
        if database.exists() and not self._path.exists():
            raise ValueError("Expected a dedicated passage index directory")
        if not database.exists():
            self._publish({}, set())
            database.touch(mode=0o600, exist_ok=False)
        with ExitStack() as resources:
            self._db = CachedSQLite(path=database)
            resources.callback(self._db.close)
            self._table = self._db.table("vectors")
            # SQLite otherwise prefers the scope index even for one changed memory.
            self._by_id = f"{self._table} INDEXED BY {self._db.table('vectors__idx_memory')}"
            tables = (self._table, self._db.table("leases"))
            for sql in sqlite_statements(self._db.table_prefix):
                if any(table in sql for table in tables):
                    self._db.execute(sql)
            lease = SqlLease(self._db)
            if not lease.try_acquire():
                raise RuntimeError("Passage index already in use")
            resources.callback(lease.release)
            lease.start()
            self._vectors = CachedVectorIndex(self._db)
            self._restore()
            self._resources = resources.pop_all()

    def __enter__(self) -> PassageVectors:
        return self

    def __exit__(self, *exc: Any) -> None:
        self.close()

    def close(self) -> None:
        with self._writer, self._reader:
            with self._state:
                self._closed = True
                self._lookup = None
            self._resources.close()

    @property
    def items(self) -> set[str]:
        with self._state:
            return set() if self._closed else set(self._active)

    @property
    def needs_recovery(self) -> bool:
        """An empty or unchanged inventory still needs to reconcile interrupted SQL writes."""
        with self._state:
            return bool(self._pending) and not self._closed

    def warm(self) -> bool:
        """Preload the owner's published scope. Allow foreground query encoding to overlap."""
        if not self._writer.acquire(blocking=False):
            return False
        try:
            if self._closed or self._withdraw_only or self._pending or not self._active:
                return False
            snapshot, _, labels = self._visible(None)
            rows = sum(ref["count"] for ref in snapshot.values())
            return self._vectors.warm(_DOMAIN, _USER, _TYPE, labels, [_LEVEL], rows=rows, dim=self._embedder.dim)
        finally:
            self._writer.release()

    def _publish(self, active: dict[str, Row], pending: set[str]) -> None:
        state = dict(space=self._space, active=active, pending=sorted(pending))
        output = NamedTemporaryFile(dir=self._path.parent, delete=False)
        tmp = Path(output.name)
        try:
            with output:
                output.write(json.dumps(state, separators=(",", ":")).encode())
                output.flush()
                os.fsync(output.fileno())
            with self._state:
                tmp.replace(self._path)
                self._active, self._pending = active, pending
                self._lookup = None
        finally:
            tmp.unlink(missing_ok=True)

    def _metadata(self, ids: list[str] | None = None) -> dict[str, Row]:
        # In the previous reference facet the unit was the segment ID, copied into period.
        found = {}
        for group in chunks(ids) if ids is not None else [()]:
            extra = f" AND memory_id IN ({placeholders(len(group))})" if group else ""
            sql = (f"SELECT memory_id, label_id, period, COUNT(*) AS n, MIN(chunk) AS first, MAX(chunk) AS last "
                   f"FROM {self._by_id if group else self._table} WHERE {_WHERE}{extra} "
                   f"GROUP BY memory_id, label_id, period")
            for row in self._db.fetch_all(sql, (*_SCOPE, *group)):
                mid = row["memory_id"]
                if mid in found or row["first"] != 0 or row["last"] != row["n"] - 1:
                    raise ValueError("Inconsistent passage chunks")
                found[mid] = dict(label=row["label_id"], segment=row["period"], count=row["n"])
        return found

    def _restore(self) -> None:
        state = json.loads(self._path.read_bytes())
        active, pending = state["active"], set(state["pending"])
        if self._withdraw_only:
            # Keep a disabled encoder from replacing the published space. Only
            # withdrawals are permitted until a new owner verifies an encoder.
            self._space = state["space"]
        if self.existing_only and (state["space"] != self._space or pending):
            raise ValueError("No compatible published vector index")
        if state["space"] != self._space:
            active, pending = {}, pending.union(active)
            self._publish(active, pending)
        metadata = self._metadata()
        seen = set()
        for item, ref in active.items():
            mid = ref["memory"]
            if item in pending or mid in seen or mid not in metadata or not ref["source"]:
                raise ValueError("Invalid passage reference")
            if any(ref.get(k, v) != v for k, v in metadata[mid].items()):
                raise ValueError("Mismatched passage reference")
            ref.update(metadata[mid])
            seen.add(mid)
        # A crash may leave either the old or the newly committed rows outside the manifest.
        if self.existing_only and metadata.keys() != seen:
            raise ValueError("Pending vector recovery")
        self._withdraw(metadata.keys() - seen)
        if pending:
            self._publish(active, set())
        else:
            self._active, self._pending = active, pending

    def _encode(self, texts: list[str], *, query: bool) -> list[list[float]]:
        try:
            vectors = self._embedder.embed(texts, query=query, instruct=_TASK if query else "")
        except PermissionError:
            raise
        except (OSError, RuntimeError, ValueError) as error:
            raise EmbeddingUnavailable("Passage encoder unavailable") from error
        if len(vectors) != len(texts) or any(
            len(v) != self._embedder.dim or not all(map(math.isfinite, v)) or not any(v) for v in vectors
        ):
            raise EmbeddingUnavailable("Invalid passage embeddings")
        return vectors

    def _write(self, batch: list[_Document]) -> dict[str, Row]:
        texts = [text for doc in batch for text in doc.texts]
        vectors = [v for part in chunks(texts, _EMBED_BATCH) for v in self._encode(list(part), query=False)]
        entries = {}
        offset = 0
        with self._db.transaction():
            for doc in batch:
                mid, segment = "mem_" + doc.digest[:32], "passage_" + doc.digest[:24]
                count = len(doc.texts)
                target = VectorDoc(_DOMAIN, _USER, _TYPE, mid, _LEVEL, segment, 0, 0, "owner", doc.version)
                self._vectors.replace(target, vectors[offset:offset + count])
                offset += count
                entries[doc.item] = dict(memory=mid, source=_digest(doc.item), digest=doc.digest,
                                         version=doc.version, segment=segment, count=count, label=target.label_id)
            metadata = self._metadata([r["memory"] for r in entries.values()])
            for entry in entries.values():
                if metadata.get(entry["memory"]) != {k: entry[k] for k in ("label", "segment", "count")}:
                    raise RuntimeError("Missing Kristal vector write")
        return entries

    def _withdraw(self, obsolete: set[str]) -> None:
        if not obsolete:
            return
        with self._db.transaction() as tx:
            for ids in chunks(sorted(obsolete)):
                tx.execute(f"DELETE FROM {self._by_id} WHERE {_WHERE} AND memory_id IN ({placeholders(len(ids))})",
                           (*_SCOPE, *ids))

    def sync(self, documents: Iterable[Row], *, retain: set[str] | None = None) -> dict[str, int]:
        """Publish a complete authorized snapshot. Validate it before withdrawing any items."""
        if self.existing_only:
            raise PermissionError("A reader cannot publish vector changes")
        with self._writer:
            if self._closed:
                raise RuntimeError("Passage index is closed")
            retained = set(retain or ())
            if not retained <= self._active.keys():
                raise ValueError("Unknown retained item")
            same = {key: self._active[key] for key in retained}
            changed = {}
            for row in documents:
                if self._withdraw_only:
                    raise RuntimeError("A verified encoder is required to publish vectors")
                doc = _Document.parse(row)
                if doc.item in same or doc.item in changed:
                    raise ValueError("Duplicate passage identity")
                if self._active.get(doc.item, {}).get("digest") == doc.digest:
                    same[doc.item] = self._active[doc.item]
                else:
                    changed[doc.item] = doc
            removed = (self._pending | self._active.keys()) - same.keys() - changed.keys()
            stats = dict(updated=len(changed), removed=len(removed), unchanged=len(same))
            if not changed and not removed:
                return stats
            if not self._pending and len(same) == len(self._active):
                # An append cannot invalidate published rows. If interrupted, the next
                # owner removes unreferenced SQL rows when restoring the manifest.
                with self._state:
                    self._pending = set(changed)
                active = same
            else:
                obsolete = {ref["memory"] for item, ref in self._active.items() if item not in same}
                if self._pending:
                    obsolete.update(self._metadata().keys() - {ref["memory"] for ref in same.values()})
                self._publish(same, removed | changed.keys())
                self._withdraw(obsolete)
                active = same.copy()
            for batch in _batches(changed.values()):
                active.update(self._write(batch))
            self._publish(active, set())
            return stats

    def _visible(self, allowed: set[str] | None) -> tuple[dict[str, Row], dict[str, str], list[str]]:
        """Only the full publication's reverse lookup is reusable across requests."""
        with self._state:
            snapshot, lookup = self._active, self._lookup
        if lookup is None:
            reverse = {ref["memory"]: key for key, ref in snapshot.items()}
            labels = sorted({ref["label"] for ref in snapshot.values()})
            lookup = reverse, labels
            with self._state:
                if self._active is snapshot:
                    self._lookup = lookup
        if allowed is None or snapshot.keys() <= allowed:
            return snapshot, *lookup
        # Keep the same one-owner SQL pages across legacy and current labels.
        # Only these memory IDs compete for the top results.
        visible = {snapshot[key]["memory"]: key for key in allowed if key in snapshot}
        return snapshot, visible, lookup[1]

    def query(self, term: str, limit: int = 20, *, allowed: set[str] | None = None) -> list[Row]:
        """Score only a live snapshot and collapse chunks before applying the result limit."""
        with self._reader:
            if self._closed:
                raise RuntimeError("Passage index is closed")
            if self._withdraw_only or limit <= 0 or not term.strip():
                return []
            snapshot, visible, labels = self._visible(allowed)
            if not visible:
                return []
            [vector] = self._encode([term], query=True)
            hits = self._vectors.nearest(_DOMAIN, _USER, _TYPE, vector, labels, [_LEVEL], limit,
                                        best_per_memory=visible.keys())
            result = []
            for hit in hits:
                if hit.score <= 0 or hit.memory_id not in visible:
                    continue
                item = visible[hit.memory_id]
                ref = snapshot[item]
                if not 0 <= hit.chunk < ref["count"] or not math.isfinite(hit.score):
                    raise ValueError("Invalid passage hit")
                result.append(dict(item=item, version=ref["version"], chunk=hit.chunk,
                                   score=hit.score, segment=ref["segment"]))
            with self._state:
                return [hit for hit in result if self._active.get(hit["item"]) is snapshot[hit["item"]]]
