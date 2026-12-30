"""Publish on-device TiMem interpretations against a single authorized index.

The derived cache contains only TiMem's reusable batches. A reader reconstructs
citations from the same snapshot as the ordinary directions. Neither the MLX
worker nor a partial update holds the index writer lock.
"""

from __future__ import annotations

import fcntl
import json
import os
import sqlite3
import stat
from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager
from pathlib import Path
from typing import NamedTuple

from reflect_evidence import packets
from story_evolution import EVENT_FIELDS
from story_sources import readonly

BATCH = 4
REFERENCE_FIELDS = EVENT_FIELDS | {"offset", "original"}
CACHE = "reflection.json"
TEXT = ("title", "what", "why", "change", "uncertainty")
PURSUIT = ("track", "question", "relation")
INVALID_CACHE = (ValueError, KeyError, TypeError, AttributeError, IndexError, OverflowError, RecursionError)


class Reader(NamedTuple):
    """Keep inference, cache replay and progress accounting on the same reader."""

    name: str
    version: str
    engine: Callable
    count: Callable
    projects: dict

    def run(self, inputs, model, cache, **options):
        if self.projects:
            options["projects"] = self.projects
        return self.engine(inputs, model, cache, **options)

    def matches(self, saved: dict) -> bool:
        return saved.get("reader") == self.name and saved.get("version") == self.version


def _reader(support: Path) -> Reader | None:
    import local_reflection

    name = getattr(local_reflection, "READER", None)
    projects = {}
    try:
        if name == "pursuits":
            from memory_attribution import load
            from timem_pursuits import evolve, work_count

            projects = load(support).get("projects", {})
            run, count = evolve, work_count
        elif name == "reflection":
            from timem_reflection import replay

            run, count = replay, len
        else:
            return None
        version = local_reflection.version(support)
    except (ImportError, OSError, ValueError):
        # A missing on-device reader must not silently expose another reader's cache.
        return None
    return Reader(name, version, run, count, projects) if version else None


class CachedOnly:
    """Replay cached results after an index change without loading model weights."""

    def __init__(self, version: str) -> None:
        self.version = version

    def generate(self, prompt: str, raw: bytes | None) -> str:
        raise RuntimeError("Generation during cache-only replay")


@contextmanager
def _lock(path: Path, *, wait: bool = True) -> Iterator[bool]:
    fd = os.open(path, os.O_CREAT | os.O_NOFOLLOW | os.O_RDWR, 0o600)
    with os.fdopen(fd, "rb+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        except BlockingIOError:
            yield False
        else:
            yield True


def _load(path: Path) -> dict:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            mode = os.fstat(fd).st_mode
            if not stat.S_ISREG(mode) or mode & 0o077:
                return {}
            saved = json.load(stream)
    except (OSError, ValueError, RecursionError):
        return {}
    return saved if isinstance(saved, dict) and isinstance(saved.get("cache"), dict) else {}


def _replace(path: Path, stamp: str, reader: Reader | None, cache: dict) -> None:
    """Caller holds the commit lock. Readers see a complete file or no file."""
    temp = path.with_suffix(".part")
    temp.unlink(missing_ok=True)
    if not cache or not reader:
        path.unlink(missing_ok=True)
        return
    try:
        fd = os.open(temp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(
                {"stamp": stamp, "version": reader.version, "reader": reader.name, "cache": cache},
                stream,
                ensure_ascii=False,
                allow_nan=False,
                separators=(",", ":"),
            )
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)


def _store(path: Path, stamp: str, reader: Reader | None, cache: dict, current: Callable[[], bool]) -> bool:
    with _lock(path.with_suffix(".commit")):
        if not current():
            return False
        _replace(path, stamp, reader, cache)
        return True


def _snapshot(index: Path, stamp: str) -> list[list[dict]] | None:
    if not index.is_file() or index.is_symlink():
        return None
    with closing(readonly(index)) as db:
        db.execute("begin")
        if db.execute("select stamp from state").fetchone()[0] != stamp:
            return None
        return packets(db)


def _reuse(inputs: list[list[dict]] | None, reader: Reader, saved: dict) -> tuple[list, dict, int]:
    if not reader.matches(saved) or not inputs:
        return [], {}, 0
    try:
        return reader.run(inputs, CachedOnly(reader.version), saved["cache"], limit=0, current=lambda: True)
    except INVALID_CACHE:
        return [], {}, 0


def prune(support: Path, index: Path, stamp: str, current: Callable[[], bool]) -> bool:
    """Drop withdrawn inputs on sync, including interrupted writes from a prior run."""
    path = index.parent / CACHE
    with _lock(path.with_suffix(".commit")):
        path.with_suffix(".part").unlink(missing_ok=True)
        if not path.exists() and not path.is_symlink():
            return True
        saved = _load(path)
        reader = _reader(support)
        if reader and saved.get("stamp") == stamp and reader.matches(saved):
            return True
        if not current():
            return False
        cache = {}
        if reader and reader.matches(saved):
            try:
                _, cache, _ = _reuse(_snapshot(index, stamp), reader, saved)
            except (sqlite3.Error, OSError, *INVALID_CACHE):
                # A corrupt optional projection must never retain withdrawn inputs.
                cache = {}
        _replace(path, stamp, reader, cache)
        return True


def reflect(support: Path, index: Path, stamp: str, current: Callable[[], bool]) -> dict:
    """Keep one model warm for several steps and checkpoint each verified result."""
    from local_reflection import open_model

    path = index.parent / CACHE
    done = total = 0

    def result(status: str) -> dict:
        return {"status": status, "stamp": stamp, "stats": {"completed": done, "total": total}}

    with _lock(path.with_suffix(".lock"), wait=False) as acquired:
        if not acquired:
            return result("busy")
        try:
            reader = _reader(support)
            if not reader:
                removed = _store(path, stamp, None, {}, current)
                return result("unavailable" if removed else "changed")
            inputs = _snapshot(index, stamp)
            if inputs is None or not current():
                return result("changed")
            total = reader.count(inputs)
            saved = _load(path)
            _, cache, done = _reuse(inputs, reader, saved)
            stale = saved.get("stamp") != stamp or not reader.matches(saved) or saved.get("cache") != cache
            if (
                stale
                and (saved or path.exists() or path.is_symlink())
                and not _store(path, stamp, reader, cache, current)
            ):
                return result("changed")
            if done == total:
                return result("ready")
            with open_model(support) as model:
                if model is None:
                    return result("unavailable")
                if model.version != reader.version:
                    return result("changed")
                for _ in range(BATCH):
                    _, cache, count = reader.run(inputs, model, cache, limit=1, current=current)
                    if not done < count <= total:
                        return result("failed")
                    if _reader(support) != reader or not _store(path, stamp, reader, cache, current):
                        return result("changed")
                    done = count
                    if done == total:
                        break
            return result("ready" if done == total else "partial")
        except Exception:  # noqa: BLE001
            # Process boundary. Do not log prompts, private paths or model output.
            return result("failed" if current() else "changed")


def _visible(items: list[dict], inputs: list[list[dict]], request: dict) -> Iterator[dict]:
    by_id = {event["id"]: event for packet in inputs for event in packet}
    lower, upper = request.get("start"), request.get("end")
    query = request.get("query", "").strip().casefold()
    for item in items:
        lo, hi = item["basisStart"], item["basisEnd"]
        if (lower is not None and lo < lower) or (upper is not None and hi >= upper):
            continue
        if not lo <= item["start"] <= item["end"] <= hi:
            continue
        events = item["events"]
        if not events or any(by_id.get(e["id"]) != e or not lo <= e["at"] <= hi for e in events):
            continue
        result = {k: item[k] for k in (*TEXT, "id", "start", "end", "basisStart", "basisEnd")}
        result.update({k: item.get(k, "") for k in (*PURSUIT, "predecessor")})
        if not all(isinstance(result[k], str) for k in (*PURSUIT, "predecessor")):
            continue
        if query and not (
            any(query in result[k].casefold() for k in (*TEXT, "question", "relation"))
            or any(query in e["quote"].casefold() for e in events)
        ):
            continue
        result["events"] = [{k: v for k, v in event.items() if k in REFERENCE_FIELDS} for event in events]
        yield result


def read(db: sqlite3.Connection, index: Path, stamp: str, request: dict) -> list[dict]:
    """Rebind every cached reference against current, verified original text."""
    saved = _load(index.parent / CACHE)
    if saved.get("stamp") != stamp:
        return []
    try:
        reader = _reader(index.parents[2])
        if not reader or not reader.matches(saved):
            return []
        inputs = packets(db)
        items, _, _ = _reuse(inputs, reader, saved)
        visible = sorted(_visible(items, inputs, request), key=lambda r: (r["start"], r["end"], r["id"]))
        identifiers = {item["id"] for item in visible}
        for item in visible:
            if item["predecessor"] not in identifiers or item["predecessor"] == item["id"]:
                item["predecessor"] = ""
        return visible
    except (sqlite3.Error, OSError, *INVALID_CACHE):
        # A malformed optional cache has no authority to produce a citation.
        return []
