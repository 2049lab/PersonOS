"""Publish a consistent revision of the private, source-specific Kristal library."""

from __future__ import annotations

import ctypes
import json
import os
import re
import sqlite3
import tempfile
import time
from contextlib import closing
from pathlib import Path

from channels import OWNER, disabled
from collect import archive_zone, encode, get, mark
from mcp import ROOT, STATE, Failure
from project import all_rows, cached, digest, document, transcript_chunks

APP, USER = "personos", "local"


def stamp(path):
    if not path.exists():
        return None
    if path.resolve() != path:
        raise Failure("unsafe-library")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as src:
        if any(
            src.execute(f"SELECT 1 FROM {table} LIMIT 1").fetchone()
            for table in ("kristal_permissions", "kristal_blobs")
        ):
            raise Failure("review-local-permissions")
        rows = list(
            src.execute("""SELECT item_id,version,visibility,owner_app_id,user_id,updated_at
                                  FROM kristal_items ORDER BY item_id""")
        )
        if any(r[2:5] != ("app", APP, USER) for r in rows):
            raise Failure("review-local-visibility")
        return digest(encode(rows))


def copy_store(src, dest):
    with (
        closing(sqlite3.connect(src.as_uri() + "?mode=ro", uri=True)) as source,
        closing(sqlite3.connect(dest)) as target,
    ):
        source.backup(target)


def revision(db, dest, rows):
    """Native conversation writes merge messages. Replace superseded chunks only on a staging copy."""
    from kristal import Kristal
    from kristal.api.common import Caller

    path = dest / "kristal.db"
    old, external, stale = {}, {}, set()
    zone = archive_zone(db)
    off = disabled(db)
    if path.exists():
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as src:
            for item_id, ext, raw in src.execute("SELECT item_id,external_id,metadata FROM kristal_items"):
                meta = json.loads(raw)
                kind = meta["record_type"]
                old[ext] = (item_id, meta.get("sync_digest"))
                if kind in ("recording", "event"):
                    external[(kind, meta[kind + "_id"])] = ext
                if OWNER.get(kind) in off or kind == "transcript" or meta.get("sync_id"):
                    stale.add(ext)
    records = {key: data for key, data, _ in cached(db, "recording")}
    if db.execute("SELECT 1 FROM queue WHERE checked=0 AND kind='transcript' LIMIT 1").fetchone():
        raise Failure("incomplete-transcripts")

    restored_links = get(db, "restore_links", {})

    def incoming():
        for restored in get(db, "restore_docs", []):
            if OWNER[restored["metadata"]["record_type"]] not in off:
                yield restored
        for entry in rows:
            kind = entry["kind"]
            if OWNER[kind] in off:
                continue
            native = entry["meta"].get(kind + "_id")
            yield document(entry, zone, external.get((kind, native)) or restored_links.get(entry["id"]))
        if "transcript" in off:
            return
        for rid, t, seen in cached(db, "transcript"):
            rec = records[rid]
            yield from transcript_chunks(rid, rec["started_at"], rec.get("title"), t, seen, zone)

    expected, additions = set(), []
    for item in incoming():
        ext = item["external_id"]
        if ext in expected:
            raise Failure("duplicate-external-id")
        expected.add(ext)
        stale.discard(ext)
        fingerprint = digest(encode(item))
        if old.get(ext, (None, None))[1] != fingerprint:
            item["metadata"]["sync_digest"] = fingerprint
            additions.append(item)
    if not additions and not stale:
        return False
    with Kristal(
        app=APP, data_dir=str(dest), storage="sqlite", pipeline="off", llm_provider="mock", log_level="ERROR"
    ) as k:
        caller = Caller(APP, k.account_domain, USER, None, "aksk")
        for ext in stale:
            k.services.items.delete(caller, old[ext][0])
        for i in range(0, len(additions), 10):
            batch = additions[i : i + 10]
            result = k.add(items=batch, user_id=USER)
            if len(result) != len(batch) or any(
                r["status"] not in {"accepted", "updated", "duplicate"} for r in result
            ):
                raise Failure("archive-rejected-batch")
    with closing(sqlite3.connect(path)) as src:
        actual = {r[0] for r in src.execute("SELECT external_id FROM kristal_items WHERE visibility='app'")}
        if actual != (expected | set(old)) - stale or src.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            raise Failure("archive-readback")
        src.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    return True


def exchange_dirs(left, right):
    # renamex_np(RENAME_SWAP) keeps live readers on the previous complete directory.
    swap = ctypes.CDLL(None, use_errno=True).renamex_np
    swap.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
    if swap(os.fsencode(left), os.fsencode(right), 2) != 0:
        raise OSError(ctypes.get_errno(), "archive-swap")


def publish(db, rows=None):
    account = get(db, "account")
    if not re.fullmatch("[0-9a-f]{64}", account or ""):
        raise Failure("invalid-account")
    live = ROOT / "Sayver" / account / "Kristal"
    if live.resolve() != live:
        raise Failure("unexpected-archive-path")
    live.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = live / "kristal.db"
    before = stamp(path)
    if get(db, "published") not in (None, before):
        raise Failure("archive-changed-outside-sync")
    if not get(db, "dirty") and before:
        return False
    with tempfile.TemporaryDirectory(dir=STATE, prefix="build-") as tmp:
        dest = Path(tmp) / "Kristal"
        dest.mkdir(mode=0o700)
        if before:
            copy_store(path, dest / "kristal.db")
        changed = revision(db, dest, all_rows(db) if rows is None else rows)
        if changed:
            if before != stamp(path):
                raise Failure("local-change-during-sync")
            if before:
                exchange_dirs(dest, live)
                if not get(db, "published"):
                    dest.rename(STATE / ("original-" + str(time.time_ns())))
            else:
                dest.rename(live)
        with db:
            mark(db, "published", stamp(path))
            mark(db, "dirty", False)
            mark(db, "restore_docs", [])
            mark(db, "restore_links", {})
    return changed
